"""Keep a sound card's stand-in volume control and an LG TV's volume in step.

The HDMI card has no volume of its own, so it is given a user-defined ALSA
control that does nothing. PipeWire takes that control for the card's hardware
volume: it leaves the digital signal at full scale and moves the control. This
program is what makes the control mean something. A change to the control is
sent to the TV, and a change on the TV (its own remote) is written back to the
control, so the desktop's volume slider is the TV's volume.

The TV is the authority: its level is adopted whenever the connection comes
up, unless the control was moved while the TV could not be reached and that
was a moment ago (the TV is still starting after a wake): then that change is
what the person wants, and it is sent. A session's audio manager writes its
saved level into the control when it starts, which may be any level at all,
so for the first seconds of a login session changes to the control are put
back instead of sent on.

Usage:
    tv-volume run HOST CARD CONTROL KEY_FILE
    tv-volume pair HOST        (accept the prompt on the TV; prints the key)
"""

import asyncio
import json
import pathlib
import ssl
import sys
import time

import websockets

REGISTRATION = pathlib.Path("@registration@")

# For this long after a login session starts, changes to the control are its
# audio manager's, not a person's: put the TV's level back instead of sending
# them on. The audio manager writes within a second or two.
STARTUP_GUARD = 15.0
# logind keeps one file per login session here; a desktop login has a seat.
SESSIONS = pathlib.Path("/run/systemd/sessions")
# A change made while the TV could not be reached is sent once it can be, if
# it is no older than this: the TV takes up to a minute or so to answer after
# it is turned on. Older ones are dropped, so a TV turned on much later does
# not jump to a level somebody set blind.
PENDING_MAX_AGE = 120.0
# After a local change the TV reports the intermediate levels it passes
# through; those must not be written back while the slider is still moving.
LOCAL_HOLD = 1.5
RECONNECT_DELAY = 2.0


def boottime():
    """Seconds since boot, counting the time spent asleep."""
    return time.clock_gettime(time.CLOCK_BOOTTIME)


def slept():
    """Seconds spent asleep since boot."""
    return boottime() - time.monotonic()


def log(*words):
    print(*words, flush=True)


class Tv:
    """One connection to the TV's control service (webOS SSAP)."""

    def __init__(self, host):
        self.url = f"wss://{host}:3001"
        # The TV presents LG's factory certificate, the same on every set and
        # for no particular name: there is nothing to verify it against.
        self.tls = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        self.tls.check_hostname = False
        self.tls.verify_mode = ssl.CERT_NONE
        self.socket = None
        self.serial = 0

    async def connect(self, key, prompt_timeout=None):
        """Register with the TV. Returns the client key it accepts."""
        self.socket = await websockets.connect(
            self.url, ssl=self.tls, open_timeout=8, ping_interval=10, ping_timeout=10
        )
        payload = json.loads(REGISTRATION.read_text())
        if key:
            payload["client-key"] = key
        await self.socket.send(json.dumps({"type": "register", "id": "register", "payload": payload}))
        async with asyncio.timeout(prompt_timeout or 10):
            async for raw in self.socket:
                message = json.loads(raw)
                if message.get("type") == "registered":
                    return message["payload"]["client-key"]
                if message.get("type") == "error":
                    raise RuntimeError(f"TV refused registration: {message.get('error')}")
                if message.get("payload", {}).get("pairingType") == "PROMPT" and not prompt_timeout:
                    raise RuntimeError("TV does not accept the stored key and asks to pair again")
        raise RuntimeError("TV closed the connection during registration")

    async def send(self, kind, uri, payload=None):
        self.serial += 1
        await self.socket.send(
            json.dumps({"type": kind, "id": f"{kind}-{self.serial}", "uri": uri, "payload": payload or {}})
        )

    async def close(self):
        if self.socket:
            await self.socket.close()


def volume_status(payload):
    """(volume, muted) from a getVolume answer of either webOS flavour."""
    status = payload.get("volumeStatus", payload)
    if "volume" not in status:
        return None
    return int(status["volume"]), bool(status.get("muteStatus", status.get("muted", False)))


class Control:
    """The stand-in ALSA control: a 0-100 volume and a playback switch."""

    def __init__(self, card, name):
        import alsaaudio

        self.raw = alsaaudio.VOLUME_UNITS_RAW
        self.mixer = alsaaudio.Mixer(control=name, device=f"hw:{card}")

    def fileno(self):
        return self.mixer.polldescriptors()[0][0]

    def read(self):
        self.mixer.handleevents()
        # getmute reports the switch inverted: 1 is "playback off"
        return int(self.mixer.getvolume(units=self.raw)[0]), bool(self.mixer.getmute()[0])

    def write(self, volume, muted):
        current = self.read()
        if current[0] != volume:
            self.mixer.setvolume(volume, units=self.raw)
        if current[1] != muted:
            self.mixer.setmute(1 if muted else 0)


class Guard:
    """The first seconds of a login session, in which a change to the control
    is its audio manager's and not a person's."""

    @staticmethod
    def session_starts():
        """When each session on a seat (a desktop login, not SSH or a service
        session) started, on the monotonic clock."""
        starts = []
        try:
            for entry in SESSIONS.iterdir():
                if not entry.name.isdigit():
                    continue
                fields = dict(line.split("=", 1) for line in entry.read_text().splitlines() if "=" in line)
                if "SEAT" in fields:
                    # logind records the start in microseconds
                    starts.append(int(fields["MONOTONIC"]) / 1e6)
        except (OSError, ValueError, KeyError):
            pass
        return starts

    def active(self):
        now = time.monotonic()
        return any(0 <= now - start < STARTUP_GUARD for start in self.session_starts())


class Pending:
    """A change a person made to the control that the TV has not been told."""

    def __init__(self):
        self.at = None

    def note(self):
        self.at = boottime()

    def take(self):
        """Whether there is one recent enough to send; forgets it either way."""
        at, self.at = self.at, None
        return at is not None and boottime() - at <= PENDING_MAX_AGE


class Bridge:
    """Keeps the control and the TV in step over one connection."""

    def __init__(self, tv, control, guard, pending):
        self.tv = tv
        self.control = control
        self.tv_state = None
        self.guard = guard
        self.pending = pending
        self.hold_until = 0.0
        self.changed = asyncio.Event()
        self.slept = slept()

    def asleep_since_connect(self):
        """The TV drops its connections when the machine sleeps, and nothing
        says so until a ping goes unanswered: what is sent in that time is
        lost."""
        return slept() - self.slept > 1

    def control_changed(self):
        """The control moved: the slider, a media key, or our own write."""
        state = self.control.read()
        if state == self.tv_state:
            return
        if self.guard.active():
            if self.tv_state is not None:
                log(f"session start: control went to {state}, putting the TV's {self.tv_state} back")
                self.control.write(*self.tv_state)
            return
        if self.tv_state is None:
            # not known yet what the TV is at: sent once it has said
            self.pending.note()
            return
        self.hold_until = time.monotonic() + LOCAL_HOLD
        self.changed.set()

    async def push(self):
        """Send the control's latest state to the TV, one change at a time."""
        while True:
            await self.changed.wait()
            self.changed.clear()
            if self.asleep_since_connect():
                self.pending.note()
                raise ConnectionError("the machine slept")
            volume, muted = self.control.read()
            if volume != self.tv_state[0]:
                log(f"control -> TV: volume {volume}")
                await self.tv.send("request", "ssap://audio/setVolume", {"volume": volume})
            if muted != self.tv_state[1]:
                log(f"control -> TV: mute {muted}")
                await self.tv.send("request", "ssap://audio/setMute", {"mute": muted})
            self.tv_state = (volume, muted)

    async def settle(self):
        """Once the slider has rested, whatever the TV says is the level."""
        while True:
            await asyncio.sleep(0.5)
            if self.asleep_since_connect():
                raise ConnectionError("the machine slept")
            if self.tv_state and time.monotonic() >= self.hold_until and not self.changed.is_set():
                if self.control.read() != self.tv_state:
                    log(f"TV -> control: {self.tv_state}")
                    self.control.write(*self.tv_state)

    async def listen(self):
        await self.tv.send("subscribe", "ssap://audio/getVolume")
        async for raw in self.tv.socket:
            state = volume_status(json.loads(raw).get("payload", {}))
            if state is None:
                continue
            first = self.tv_state is None
            self.tv_state = state
            if first and self.pending.take() and self.control.read() != state:
                log(f"sending on the change made while the TV was away (it is at {state})")
                self.hold_until = time.monotonic() + LOCAL_HOLD
                self.changed.set()
        raise ConnectionError("the TV closed the connection")

    async def run(self):
        async with asyncio.TaskGroup() as tasks:
            tasks.create_task(self.listen())
            tasks.create_task(self.push())
            tasks.create_task(self.settle())
            # listen() fails when the TV goes away; that ends the group


class Watch:
    """Follows the control for the life of the program, connected or not."""

    def __init__(self, control, guard, pending):
        self.control = control
        self.guard = guard
        self.pending = pending
        self.bridge = None
        self.last = control.read()

    def control_changed(self):
        if self.bridge:
            self.bridge.control_changed()
            self.last = self.control.read()
            return
        state = self.control.read()
        if state != self.last and not self.guard.active():
            self.pending.note()
        self.last = state


async def run(host, card, name, key_file):
    key = pathlib.Path(key_file).read_text().strip()
    control = Control(card, name)
    guard = Guard()
    pending = Pending()
    watch = Watch(control, guard, pending)
    asyncio.get_running_loop().add_reader(control.fileno(), watch.control_changed)
    connected = False
    while True:
        tv = Tv(host)
        try:
            await tv.connect(key)
            log("connected to the TV")
            connected = True
            watch.bridge = Bridge(tv, control, guard, pending)
            await watch.bridge.run()
        except* (OSError, TimeoutError, websockets.WebSocketException) as errors:
            # a TV that is off or asleep is the normal case: say so once
            if connected:
                log("lost the TV:", "; ".join(str(e) or type(e).__name__ for e in errors.exceptions))
            connected = False
        finally:
            watch.bridge = None
            watch.last = control.read()
            await tv.close()
        await asyncio.sleep(RECONNECT_DELAY)


async def pair(host):
    tv = Tv(host)
    print("Accept the prompt on the TV...", file=sys.stderr)
    print(await tv.connect(None, prompt_timeout=120))
    await tv.close()


def main():
    match sys.argv[1:]:
        case ["run", host, card, name, key_file]:
            asyncio.run(run(host, card, name, key_file))
        case ["pair", host]:
            asyncio.run(pair(host))
        case _:
            sys.exit(__doc__)


if __name__ == "__main__":
    main()
