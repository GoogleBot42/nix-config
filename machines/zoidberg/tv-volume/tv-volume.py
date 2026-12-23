"""Keep a sound card's stand-in volume control and an LG TV's volume in step.

The HDMI card has no volume of its own, so it is given a user-defined ALSA
control that does nothing. PipeWire takes that control for the card's hardware
volume: it leaves the digital signal at full scale and moves the control. This
program is what makes the control mean something. A change to the control is
sent to the TV, and a change on the TV (its own remote) is written back to the
control, so the desktop's volume slider is the TV's volume.

The TV is the authority: its level is adopted whenever the connection comes
up. A session's audio manager writes its saved level into the control when it
starts, which may be any level at all, so two things keep the control from
making the TV loud by itself: for a while after this program or a login
session starts, changes to the control are put back instead of sent on, and at
any time a single change may only raise the level by MAX_STEP_UP.

Usage:
    tv-volume run HOST CARD CONTROL KEY_FILE MAX_STEP_UP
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

# After this program or a login session starts, changes to the control are not
# a person's: put the TV's level back instead of sending them on.
STARTUP_GUARD = 45.0
# logind keeps one file per login session here; a desktop login has a seat.
SESSIONS = pathlib.Path("/run/systemd/sessions")
# After a local change the TV reports the intermediate levels it passes
# through; those must not be written back while the slider is still moving.
LOCAL_HOLD = 1.5
RECONNECT_DELAY = 5.0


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
    """The periods in which a change to the control is not a person's."""

    def __init__(self):
        self.until = time.monotonic() + STARTUP_GUARD
        self.sessions = self.current_sessions()

    @staticmethod
    def current_sessions():
        """Sessions on a seat: desktop logins, not SSH or service sessions."""
        sessions = set()
        try:
            for entry in SESSIONS.iterdir():
                if entry.name.isdigit() and "\nSEAT=" in entry.read_text():
                    sessions.add(entry.name)
        except OSError:
            pass
        return sessions

    def active(self):
        sessions = self.current_sessions()
        if sessions - self.sessions:
            log("a login session started: the TV's level wins for a while")
            self.until = time.monotonic() + STARTUP_GUARD
        self.sessions = sessions
        return time.monotonic() < self.until


class Bridge:
    def __init__(self, tv, control, guard, max_step_up):
        self.tv = tv
        self.control = control
        self.tv_state = None
        self.guard = guard
        self.max_step_up = max_step_up
        self.hold_until = 0.0
        self.changed = asyncio.Event()

    def control_changed(self):
        """The control moved: the slider, a media key, or our own write."""
        state = self.control.read()
        if self.tv_state is None or state == self.tv_state:
            return
        if self.guard.active():
            log(f"startup: control went to {state}, putting the TV's {self.tv_state} back")
            self.control.write(*self.tv_state)
            return
        if state[0] - self.tv_state[0] > self.max_step_up:
            log(f"control jumped from {self.tv_state[0]} to {state[0]}, more than {self.max_step_up} up at once: putting it back")
            self.control.write(*self.tv_state)
            return
        self.hold_until = time.monotonic() + LOCAL_HOLD
        self.changed.set()

    async def push(self):
        """Send the control's latest state to the TV, one change at a time."""
        while True:
            await self.changed.wait()
            self.changed.clear()
            volume, muted = self.control.read()
            if self.tv_state is None:
                continue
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
            # also notices a new login session before its audio manager writes
            self.guard.active()
            if self.tv_state and time.monotonic() >= self.hold_until and not self.changed.is_set():
                if self.control.read() != self.tv_state:
                    log(f"TV -> control: {self.tv_state}")
                    self.control.write(*self.tv_state)

    async def listen(self):
        await self.tv.send("subscribe", "ssap://audio/getVolume")
        async for raw in self.tv.socket:
            state = volume_status(json.loads(raw).get("payload", {}))
            if state is not None:
                self.tv_state = state
        raise ConnectionError("the TV closed the connection")

    async def run(self):
        loop = asyncio.get_running_loop()
        loop.add_reader(self.control.fileno(), self.control_changed)
        try:
            async with asyncio.TaskGroup() as tasks:
                tasks.create_task(self.listen())
                tasks.create_task(self.push())
                tasks.create_task(self.settle())
                # listen() fails when the TV goes away; that ends the group
        finally:
            loop.remove_reader(self.control.fileno())


async def run(host, card, name, key_file, max_step_up):
    key = pathlib.Path(key_file).read_text().strip()
    control = Control(card, name)
    guard = Guard()
    connected = False
    while True:
        tv = Tv(host)
        try:
            await tv.connect(key)
            log("connected to the TV")
            connected = True
            bridge = Bridge(tv, control, guard, max_step_up)
            await bridge.run()
        except* (OSError, TimeoutError, websockets.WebSocketException) as errors:
            # a TV that is off or asleep is the normal case: say so once
            if connected:
                log("lost the TV:", "; ".join(str(e) or type(e).__name__ for e in errors.exceptions))
            connected = False
        finally:
            await tv.close()
        await asyncio.sleep(RECONNECT_DELAY)


async def pair(host):
    tv = Tv(host)
    print("Accept the prompt on the TV...", file=sys.stderr)
    print(await tv.connect(None, prompt_timeout=120))
    await tv.close()


def main():
    match sys.argv[1:]:
        case ["run", host, card, name, key_file, max_step_up]:
            asyncio.run(run(host, card, name, key_file, int(max_step_up)))
        case ["pair", host]:
            asyncio.run(pair(host))
        case _:
            sys.exit(__doc__)


if __name__ == "__main__":
    main()
