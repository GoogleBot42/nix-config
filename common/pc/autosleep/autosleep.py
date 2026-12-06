"""Suspend the machine once nobody has used it for a while.

Something counts as presence, and restarts the idle window, whenever:
  - an input device delivers an event (controller, keyboard, mouse,
    remote, the gamepad Steam Input emulates)
  - the X server of a seated user's session sees input, which is where
    Steam Input's mouse-and-keyboard layouts inject theirs
  - a PipeWire stream of a seated user is running (something plays or
    records), or the set of running streams changes (a pause, a stop,
    a new player), checked once a minute
  - a logind sleep or idle inhibitor is held in block mode
    (`systemd-inhibit --what=sleep sleep infinity` keeps it awake by hand)
  - someone is logged in remotely (ssh)

So a film keeps the box up, and pausing it buys the full idle window
before the screen goes dark.
"""
import glob
import json
import os
import select
import shutil
import subprocess
import sys
import threading
import time

import evdev
from evdev import ecodes

IDLE_SECONDS = int(sys.argv[1]) * 60
TICK_SECONDS = 1
POLL_SECONDS = 60

# Steam Input's virtual gamepad re-sends its stick and trigger positions
# continuously while a game runs, so for those axes only a real deflection
# counts; buttons, mouse motion, D-pads and touch surfaces always count.
STICK_AXES = {ecodes.ABS_X, ecodes.ABS_Y, ecodes.ABS_RX, ecodes.ABS_RY}
TRIGGER_AXES = {ecodes.ABS_Z, ecodes.ABS_RZ}
STICK_DEFLECTION = 8000  # of 32767
TRIGGER_PULL = 32  # of 255


def is_activity(event):
    if event.type in (ecodes.EV_KEY, ecodes.EV_REL):
        return True
    if event.type == ecodes.EV_ABS:
        if event.code in STICK_AXES:
            return abs(event.value) >= STICK_DEFLECTION
        if event.code in TRIGGER_AXES:
            return event.value >= TRIGGER_PULL
        return True
    return False


def run(*argv):
    return subprocess.run(argv, capture_output=True, text=True)


def busctl_json(method):
    out = run(
        "busctl", "call", "--json=short", "org.freedesktop.login1",
        "/org/freedesktop/login1", "org.freedesktop.login1.Manager", method,
    ).stdout
    try:
        return json.loads(out)["data"][0]
    except (json.JSONDecodeError, KeyError, IndexError):
        return []


def sessions():
    """(user, uid, seat, class) for every logind session."""
    for session_id, uid, user, seat, _path in busctl_json("ListSessions"):
        cls = run("loginctl", "show-session", str(session_id), "--value", "-p", "Class").stdout.strip()
        yield user, uid, seat, cls


def running_streams(user, uid):
    """Ids of the user's PipeWire streams that are playing or recording."""
    out = run(
        "runuser", "-u", user, "--",
        "env", f"XDG_RUNTIME_DIR=/run/user/{uid}", "pw-dump",
    ).stdout
    try:
        objects = json.loads(out or "[]")
    except json.JSONDecodeError:
        return set()
    streams = set()
    for obj in objects:
        if obj.get("type") != "PipeWire:Interface:Node":
            continue
        info = obj.get("info") or {}
        props = info.get("props") or {}
        if props.get("media.class", "").startswith("Stream/") and info.get("state") == "running":
            streams.add(f"{user}:{props.get('application.name', '?')}:{obj.get('id')}")
    return streams


def sleep_inhibited():
    for what, _who, _why, mode, _uid, _pid in busctl_json("ListInhibitors"):
        if mode == "block" and {"sleep", "idle"} & set(what.split(":")):
            return True
    return False


class Presence:
    """The latest moment someone was seen, and through what."""

    def __init__(self):
        self.lock = threading.Lock()
        self.when = time.monotonic()
        self.source = "startup"

    def seen(self, source):
        with self.lock:
            self.when = time.monotonic()
            self.source = source

    def idle_for(self):
        with self.lock:
            return time.monotonic() - self.when, self.source


class XInputWatch:
    """Raw XInput2 events on a session's X server, read through `xinput`.

    Steam Input delivers its mouse-and-keyboard layouts through XTest, which
    never touches /dev/input; the X server is the only place they show up.
    """

    RETRY_SECONDS = 600  # a stale socket of a dead X server fails at once

    def __init__(self, presence):
        self.presence = presence
        self.watchers = {}  # (user, display) -> Popen
        self.failed_at = {}  # (user, display) -> monotonic time of the last early exit

    def displays(self, seat_users):
        for user, uid in seat_users:
            for sock in glob.glob("/tmp/.X11-unix/X*"):
                try:
                    if os.stat(sock).st_uid == uid:
                        yield user, ":" + os.path.basename(sock)[1:]
                except OSError:
                    pass

    def reconcile(self, seat_users):
        wanted = set(self.displays(seat_users))
        now = time.monotonic()
        for key, proc in list(self.watchers.items()):
            if key not in wanted or proc.poll() is not None:
                if proc.poll() is not None:
                    self.failed_at[key] = now
                proc.kill()
                del self.watchers[key]
        for user, display in wanted - set(self.watchers):
            if now - self.failed_at.get((user, display), -self.RETRY_SECONDS) < self.RETRY_SECONDS:
                continue
            # runuser resets PATH for the target user, so tools go by full path
            proc = subprocess.Popen(
                ["runuser", "-u", user, "--", "env", f"DISPLAY={display}",
                 shutil.which("stdbuf"), "-oL", shutil.which("xinput"), "--test-xi2", "--root"],
                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True,
            )
            threading.Thread(target=self.pump, args=(proc, f"X input on {display}"), daemon=True).start()
            self.watchers[(user, display)] = proc

    BURST_SECONDS = 2

    def pump(self, proc, source):
        # Only raw events come from a device, physical or XTest. The
        # compositor also parks the pointer in a corner every few minutes,
        # which arrives as one lone RawMotion among Enter, Leave and
        # DeviceChanged events; a person always produces a burst (a key or
        # button is a press and a release, motion is a stream), so a raw
        # event counts only when another came shortly before it.
        previous = None
        for line in proc.stdout:
            if not (line.startswith("EVENT") and "(Raw" in line):
                continue
            now = time.monotonic()
            if previous is not None and now - previous <= self.BURST_SECONDS:
                self.presence.seen(source)
            previous = now


def watch_input_devices(presence):
    devices = {}
    while True:
        for path in glob.glob("/dev/input/event*"):
            if path not in devices:
                try:
                    devices[path] = evdev.InputDevice(path)
                except OSError:
                    pass
        try:
            ready, _, _ = select.select(list(devices.values()), [], [], TICK_SECONDS)
        except (OSError, ValueError):
            devices.clear()
            continue
        for dev in ready:
            try:
                if any(is_activity(event) for event in dev.read()):
                    presence.seen(dev.name)
            except BlockingIOError:
                pass
            except OSError:
                devices.pop(dev.path, None)


def suspend():
    run("systemctl", "suspend")
    # systemctl returns before the sleep starts; wait for it to begin and end
    for _ in range(30):
        time.sleep(1)
        if run("systemctl", "is-active", "--quiet", "systemd-suspend.service").returncode == 0:
            break
    while run("systemctl", "is-active", "--quiet", "systemd-suspend.service").returncode == 0:
        time.sleep(1)


def main():
    presence = Presence()
    threading.Thread(target=watch_input_devices, args=(presence,), daemon=True).start()
    xinput = XInputWatch(presence)
    streams_before = set()
    logged = None
    while True:
        time.sleep(POLL_SECONDS)
        idle, source = presence.idle_for()
        if (source, int(idle // POLL_SECONDS)) != logged and idle < 2 * POLL_SECONDS:
            print(f"presence: {source}", flush=True)
        logged = (source, int(idle // POLL_SECONDS))
        sessions_now = list(sessions())
        seat_users = {(user, uid) for user, uid, seat, cls in sessions_now if seat != "" and cls == "user"}
        xinput.reconcile(seat_users)

        if any(seat == "" and cls == "user" for _u, _uid, seat, cls in sessions_now):
            presence.seen("remote login")
        if sleep_inhibited():
            presence.seen("sleep inhibitor")
        streams = set()
        for user, uid in seat_users:
            streams |= running_streams(user, uid)
        if streams:
            presence.seen("playing: " + ", ".join(sorted(streams)))
        elif streams != streams_before:
            presence.seen("playback stopped")
        streams_before = streams

        idle, source = presence.idle_for()
        if idle < IDLE_SECONDS:
            continue
        print(f"idle for {int(idle // 60)} min (last seen: {source}): suspending", flush=True)
        suspend()
        presence.seen("resume")
        print("resumed", flush=True)


if __name__ == "__main__":
    main()
