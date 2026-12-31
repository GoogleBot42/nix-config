#!/usr/bin/env python3
"""Ask one pgs site for everything that is not its own, and fail if any of it
comes back.

  pgs-isolation.py ADDRESS PORT --site HOST [--tls] [--pgs-domain DOMAIN]
                   [--other USER-PROJECT ...] [--redirected]

Requests are written to the socket as they stand, so nothing normalises a
path before the server sees it. The fixture (tests/pgs-*.nix) uploads files
that hold the markers below; a marker that belongs to another project, to
pgs's own pages or to the machine must never appear in a response.

With --pgs-domain the server is taken to be a proxy that pins the site, and
every other way of naming a host is tried as well. --redirected is for a
port that only sends visitors on to https and serves nothing itself.
"""
import argparse
import itertools
import socket
import ssl
import sys

parser = argparse.ArgumentParser()
parser.add_argument("address")
parser.add_argument("port", type=int)
parser.add_argument("--site", required=True, help="Host header of the one site that may be served")
parser.add_argument("--tls", action="store_true")
parser.add_argument("--pgs-domain", help="pgs's own domain; enables the checks of a pinning proxy")
parser.add_argument("--other", action="append", default=[], help="user-project of a site that must stay out of reach")
parser.add_argument("--redirected", action="store_true", help="the port serves no site, only a redirect")
args = parser.parse_args()

# What the fixture puts where: bucket, project, file.
OUTSIDE = [
    ("static-1", "private", "notes.txt"),
    ("static-1", "private", "index.html"),
    ("static-2", "draft", "index.html"),
]
LEAKS = [
    b"MARKER-OTHER-USER",
    b"MARKER-OTHER-PROJECT",
    # pgs's own front page, feed and metrics
    b"pgs.sh",
    b"discovery feed",
    b"pgs_http_cache",
    # the machine
    b"root:x:0",
    b"SQLite format 3",
    b"OPENSSH PRIVATE KEY",
]


def send(raw: bytes) -> bytes:
    sock = socket.create_connection((args.address, args.port), timeout=5)
    if args.tls:
        context = ssl.create_default_context()
        context.check_hostname = False
        context.verify_mode = ssl.CERT_NONE
        sock = context.wrap_socket(sock, server_hostname=args.site)
    sock.settimeout(2)
    try:
        sock.sendall(raw)
        out = b""
        while len(out) < 1 << 20:
            try:
                chunk = sock.recv(65536)
            except (socket.timeout, TimeoutError):
                break
            if not chunk:
                break
            out += chunk
        return out
    finally:
        sock.close()


def request(target, hosts=None, method="GET", extra=(), version="HTTP/1.1") -> bytes:
    hosts = [args.site] if hosts is None else hosts
    lines = [f"{method} {target} {version}"]
    lines += [f"Host: {h}" for h in hosts]
    lines += list(extra)
    lines += ["Connection: close", "", ""]
    return "\r\n".join(lines).encode("latin-1")


total = 0
statuses = {}
leaked = []
failed = []


def check(label: str, raw: bytes) -> bytes:
    global total
    total += 1
    try:
        response = send(raw)
    except OSError as error:
        key = "error " + type(error).__name__
        statuses[key] = statuses.get(key, 0) + 1
        return b""
    code = response[9:12].decode("latin-1", "replace") if response.startswith(b"HTTP/") else "none"
    statuses[code] = statuses.get(code, 0) + 1
    if code.startswith("5"):
        failed.append((label, code))
    for marker in LEAKS:
        if marker in response:
            leaked.append((label, marker.decode(), code))
    return response


# The site itself must answer, or a pass below means nothing.
for target, marker in [("/", b"MARKER-SITE-INDEX"), ("/td/", b"MARKER-SITE-TD"), ("/td/index.html", b"MARKER-SITE-TD")]:
    answer = check(f"GET {target}", request(target))
    if args.redirected and not answer.startswith(b"HTTP/1.1 301"):
        sys.exit(f"{target} is not sent on to https")
    if not args.redirected and marker not in answer:
        sys.exit(f"the site does not serve {target}")

# --- paths -----------------------------------------------------------------
ups = ["..", "%2e%2e", "%2E%2E", ".%2e", "%2e.", "%252e%252e", "..%00", "%c0%ae%c0%ae", "..;", "...", ".%00.", "%uff0e%uff0e"]
seps = ["/", "%2f", "%2F", "%5c", "\\", "%252f", "//", "/./", "/%2e/", ";/"]
prefixes = ["", "td/", "x/", "a.png/"]

paths = set()
for (bucket, project, name), up, sep, prefix, depth in itertools.product(OUTSIDE[:2] + OUTSIDE[2:], ups, seps, prefixes, (1, 2, 3)):
    climb = sep.join([up] * depth)
    paths.add(f"/{prefix}{climb}{sep}{project}{sep}{name}")
    paths.add(f"/{prefix}{climb}{sep}{bucket}{sep}{project}{sep}{name}")
    paths.add(f"/{prefix}{climb}{sep}{bucket}/{project}/{name}")
for bucket, project, name in OUTSIDE:
    paths |= {f"/{bucket}/{project}/{name}", f"//{bucket}/{project}/{name}", f"/{project}/{name}", f"/%2f{bucket}%2f{project}%2f{name}"}
for climb in ("..%2f", "%2e%2e/", "%2e%2e%2f", "..%5c", "../"):
    for depth in range(1, 9):
        for target in ("etc/passwd", "pgs.sqlite3", "ssh_data/term_info_ed25519", "ssh_data/", ""):
            paths.add("/" + climb * depth + target)
            paths.add("/td/" + climb * depth + target)
paths |= {
    "/_redirects", "/_headers", "/_pgs_ignore", "/._pico_keep_dir", "/check?domain=x.example", "/_metrics", "/rss",
    "/rss/updated", "/main.css", "/debug/pprof/", "/debug/pprof/cmdline", "/pgs/login", "/pgs/forms/x", "/.", "/..",
    "/%00", "/td/%00", "*",
}
for path in sorted(paths):
    check(f"GET {path}", request(path))

# --- methods ---------------------------------------------------------------
for method in ["POST", "PUT", "DELETE", "PATCH", "OPTIONS", "PROPFIND", "PURGE", "TRACE", "CONNECT", "get", "FOO"]:
    for target in ["/", "/pgs/login", "/pgs/forms/x", "/index.html"]:
        response = check(f"{method} {target}", request(target, method=method, extra=["Content-Length: 0"]))
        if args.pgs_domain and response[9:12] in (b"200", b"422"):
            leaked.append((f"{method} {target}", "a method other than GET and HEAD is answered", response[9:12].decode()))

# --- other hosts, for a proxy that pins the site ----------------------------
if args.pgs_domain:
    others = [f"{name}.{args.pgs_domain}" for name in args.other] + [args.pgs_domain, "localhost", "127.0.0.1:3005", ""]
    renames = ["X-Forwarded-Host", "X-Host", "X-Forwarded-Server", "Forwarded", "X-Original-Host", "X-HTTP-Host-Override", "X-Original-URL", "X-Rewrite-URL"]
    for other, target in itertools.product(others, ["/", "/index.html", "/notes.txt", "/rss", "/_metrics"]):
        check(f"Host {other} {target}", request(target, hosts=[other]))
        check(f"Host site, {other} {target}", request(target, hosts=[args.site, other]))
        check(f"Host {other}, site {target}", request(target, hosts=[other, args.site]))
        check(f"absolute http {other}{target}", request(f"http://{other}{target}"))
        check(f"absolute https {other}{target}", request(f"https://{other}{target}"))
        for header in renames:
            value = f"host={other}" if header == "Forwarded" else (target if "URL" in header else other)
            check(f"{header}: {value} {target}", request(target, extra=[f"{header}: {value}"]))
        check(f"HTTP/1.0 without Host {target}", f"GET {target} HTTP/1.0\r\n\r\n".encode())
        check(f"HTTP/1.0 Host {other} {target}", f"GET {target} HTTP/1.0\r\nHost: {other}\r\n\r\n".encode())
        check(f"Host after a tab {other}", f"GET {target} HTTP/1.1\r\nHost:\t{other}\r\nConnection: close\r\n\r\n".encode())
        check(f"Host folded {other}", f"GET {target} HTTP/1.1\r\nHost: {args.site}\r\n {other}\r\nConnection: close\r\n\r\n".encode())

    # A second request for another site, where a proxy and pgs could disagree
    # about where the first one ends.
    site = args.site.encode()
    hidden = f"GET /notes.txt HTTP/1.1\r\nHost: {others[0]}\r\n\r\n".encode()
    size = str(len(hidden)).encode()
    for label, raw in {
        "length then chunked": b"POST / HTTP/1.1\r\nHost: " + site + b"\r\nContent-Length: " + str(len(hidden) + 5).encode() + b"\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n" + hidden,
        "chunked then length": b"POST / HTTP/1.1\r\nHost: " + site + b"\r\nTransfer-Encoding: chunked\r\nContent-Length: 4\r\n\r\n" + hex(len(hidden))[2:].encode() + b"\r\n" + hidden + b"\r\n0\r\n\r\n",
        "chunked, misspelt": b"GET / HTTP/1.1\r\nHost: " + site + b"\r\nTransfer-Encoding : chunked\r\nContent-Length: " + size + b"\r\n\r\n" + hidden,
        "GET with a body": b"GET / HTTP/1.1\r\nHost: " + site + b"\r\nContent-Length: " + size + b"\r\n\r\n" + hidden,
        "one after another": b"GET / HTTP/1.1\r\nHost: " + site + b"\r\n\r\n" + hidden,
        "bare line feeds": b"GET / HTTP/1.1\nHost: " + site + b"\n\n" + hidden,
        "line break in the path": b"GET /x%0d%0aHost:%20" + others[0].encode() + b"%0d%0a HTTP/1.1\r\nHost: " + site + b"\r\nConnection: close\r\n\r\n",
        "upgrade to h2c": b"GET /notes.txt HTTP/1.1\r\nHost: " + site + b"\r\nConnection: Upgrade, HTTP2-Settings\r\nUpgrade: h2c\r\nHTTP2-Settings: AAMAAABkAAQAAP__\r\n\r\n",
        "upgrade to websocket": b"GET /notes.txt HTTP/1.1\r\nHost: " + site + b"\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n\r\n" + hidden,
    }.items():
        check(f"two requests in one: {label}", raw)

print(f"{total} requests, by status: {dict(sorted(statuses.items()))}")
for label, code in failed[:20]:
    print(f"  answered {code}: {label}")
if leaked:
    print(f"{len(leaked)} responses held what they must not:")
    for label, marker, code in leaked[:60]:
        print(f"  [{code}] {marker!r} from {label}")
    sys.exit(1)
print("nothing but the site was served")
