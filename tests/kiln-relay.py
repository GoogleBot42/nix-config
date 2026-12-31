"""What a stranger gets from the relay behind nginx (tests/kiln-relay.nix)."""
import sys
import time
import urllib.error
import urllib.request

from websockets.exceptions import InvalidStatus
from websockets.sync.client import connect

BASE = "ws://kiln.test/ws"
PAGE = "https://kiln.test"


def join(path, origin=PAGE):
    return connect(f"{BASE}/{path}", origin=origin, open_timeout=10)


def refused(path, origin=PAGE):
    try:
        join(path, origin).close()
    except InvalidStatus as error:
        return error.response.status_code
    return None


# Two meet by the code the relay made, and what one sends reaches the other.
a = join("kilnkeeper/new")
said = a.recv(timeout=5)
assert said.startswith("room "), said
code = said.split()[1]
assert len(code) == 8, code
assert a.recv(timeout=5) == "wait"
b = join(f"kilnkeeper/{code}")
assert (a.recv(timeout=5), b.recv(timeout=5)) == ("pair", "pair")
a.send(b"\x01\x02\x03")
b.send(b"\x09")
assert (b.recv(timeout=5), a.recv(timeout=5)) == (b"\x01\x02\x03", b"\x09")
b.close()
assert a.recv(timeout=5) == "gone"
a.close()
time.sleep(3)

# Nothing but that is to be had.
assert refused("kilnkeeper/new", origin="https://elsewhere.test") == 403
assert refused("another-game/new") == 404
assert refused("kitchen") == 404
assert refused("kilnkeeper/new/more") == 404
with join("kilnkeeper/abcd2345") as nowhere:
    assert nowhere.recv(timeout=5) == "none"
try:
    urllib.request.urlopen("http://kiln.test/ws/kilnkeeper/new", timeout=10)
    raise SystemExit("a plain request was answered")
except urllib.error.HTTPError as error:
    assert error.code == 400, error.code
# Until nginx has forgotten the knocking.
time.sleep(12)

# One address holds 8 connections: nginx refuses the next.
held = []
for _ in range(8):
    held.append(join("kilnkeeper/new"))
    time.sleep(0.3)
assert refused("kilnkeeper/new") == 429
for socket in held:
    socket.close()
    time.sleep(0.1)
time.sleep(12)

# The relay itself gives one address 8 rooms that stand, those just left
# included. For the next one the room that has been empty for longest gives way.
codes = [socket.recv(timeout=5).split()[1] for socket in held]
with join("kilnkeeper/new") as late:
    assert late.recv(timeout=5).startswith("room ")
for room, word in ((codes[0], "none"), (codes[7], "wait")):
    with join(f"kilnkeeper/{room}") as back:
        assert back.recv(timeout=5) == word, (room, word)
time.sleep(12)

# And only so often may one address knock.
codes = [refused("kilnkeeper/nowhere1") for _ in range(30)]
assert 429 in codes, codes
print("the relay behind nginx: all as it should be")
