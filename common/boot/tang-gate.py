"""Gate in front of tang for the fleet's initrd tailnet nodes.

usage: tang-gate LISTEN_ADDRESS PORT TANG_URL NTFY_NOTIFY NODES_JSON

NODES_JSON maps the tailnet address of each machine's initrd node to
{"host": <machine>, "address": <tailnet address of the machine itself>}.
Addresses are assigned by the control plane and cannot be chosen by a node,
unlike its name, so they are the only identity the gate goes by.

GET /adv[/<kid>] is forwarded unchecked: advertisements are public key
material and the initrd probes them to learn that a gate is reachable.
POST /rec/<kid> is served only to a pinned initrd node, still tagged
tag:initrd, whose machine is a known peer that stays silent to every
tailscale ping. A pong counts however it arrives: a machine reached through
a relay is as much up as one reached directly. Every such request is
reported to ntfy. Nothing else is answered, and anything the gate cannot
establish is a refusal.
"""
import http.server
import json
import re
import socket
import subprocess
import sys
import urllib.error
import urllib.request

LISTEN_ADDRESS, PORT, TANG_URL, NTFY_NOTIFY, NODES_JSON = sys.argv[1:6]
with open(NODES_JSON) as nodes_file:
    NODES = json.load(nodes_file)
ME = socket.gethostname()
TANG_PATH = re.compile(r"^/(adv|rec)(/[A-Za-z0-9_-]+)?$")
PINGS = 3
PING_TIMED_OUT = re.compile(r'^ping "[0-9a-fA-F.:]+" timed out$')


def tailscale(*args):
    return subprocess.run(["tailscale", *args], capture_output=True, text=True, timeout=30)


def whois(ip):
    result = tailscale("whois", "--json", ip)
    return json.loads(result.stdout)["Node"] if result.returncode == 0 else None


def known_peer(address):
    """Whether this machine's tailscaled is running and lists address as a peer."""
    result = tailscale("status", "--json")
    if result.returncode != 0:
        return False
    status = json.loads(result.stdout)
    if status.get("BackendState") != "Running":
        return False
    return any(address in (peer.get("TailscaleIPs") or []) for peer in (status.get("Peer") or {}).values())


def liveness(address):
    """"up", "down" or "unknown" for the machine at address.

    The exit status of tailscale ping cannot tell silence from a pong that
    came through a relay or from an error, so the verdict is read from what
    it prints. "down" is exactly PINGS timeouts and the final "no reply";
    whatever is not recognised is "unknown".
    """
    result = tailscale("ping", "--until-direct=false", "-c", str(PINGS), "--timeout", "5s", address)
    lines = result.stdout.splitlines()
    if any(line.startswith("pong from ") for line in lines):
        return "up"
    silent = len(lines) == PINGS and all(PING_TIMED_OUT.match(line) for line in lines)
    if result.returncode != 0 and silent and result.stderr.strip() == "no reply":
        return "down"
    return "unknown"


def decide(ip):
    """(served, who, reason) for a /rec request from ip."""
    pinned = NODES.get(ip)
    node = whois(ip)
    name = node["Name"].split(".")[0] if node else "unknown node"
    who = f"{name} ({ip})"
    if pinned is None:
        return False, who, "not the initrd node of any machine"
    host, address = pinned["host"], pinned["address"]
    who = f"the initrd of {host} ({name}, {ip})"
    if node is None:
        return False, who, "the tailnet does not know this address"
    if "tag:initrd" not in (node.get("Tags") or []):
        return False, who, "not tagged tag:initrd"
    if address == LISTEN_ADDRESS:
        return False, who, f"{host} is this machine, which is up"
    if not known_peer(address):
        return False, who, f"cannot tell whether {host} is up: it is not a known peer here"
    state = liveness(address)
    if state == "up":
        return False, who, f"{host} answers on the tailnet"
    if state != "down":
        return False, who, f"cannot tell whether {host} is up: its ping gave no clear answer"
    return True, who, f"{host} does not answer on the tailnet"


def notify(served, who, reason):
    verdict = "served" if served else "REFUSED"
    subprocess.Popen([
        NTFY_NOTIFY, "luks-unlock",
        "default" if served else "high",
        "unlock" if served else "rotating_light",
        f"tang on {ME}: {verdict} {who}",
        f"{who} asked {ME} for a LUKS recovery key: {verdict}, {reason}.",
    ])


class Gate(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.startswith("/adv") and TANG_PATH.match(self.path):
            self.forward(None)
        else:
            self.send_error(404)

    def do_POST(self):
        if not (self.path.startswith("/rec/") and TANG_PATH.match(self.path)):
            self.send_error(404)
            return
        try:
            served, who, reason = decide(self.client_address[0])
        except Exception as error:  # refusing is the only safe answer to a surprise
            served, who, reason = False, self.client_address[0], f"the gate failed to decide ({error!r})"
        notify(served, who, reason)
        self.log_message("%s %s: %s", "served" if served else "refused", who, reason)
        if not served:
            self.send_error(403)
            return
        self.forward(self.rfile.read(int(self.headers.get("Content-Length", 0))))

    def forward(self, body):
        headers = {"Content-Type": self.headers["Content-Type"]} if body else {}
        request = urllib.request.Request(TANG_URL + self.path, data=body, headers=headers)
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                status, content_type, data = response.status, response.headers.get("Content-Type"), response.read()
        except urllib.error.HTTPError as error:
            status, content_type, data = error.code, error.headers.get("Content-Type"), error.read()
        self.send_response(status)
        if content_type:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


class Server(http.server.ThreadingHTTPServer):
    def server_bind(self):
        # tailscale0 may not carry its address yet when the gate starts.
        self.socket.setsockopt(socket.IPPROTO_IP, getattr(socket, "IP_FREEBIND", 15), 1)
        super().server_bind()


Server((LISTEN_ADDRESS, int(PORT)), Gate).serve_forever()
