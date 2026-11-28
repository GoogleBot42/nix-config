"""Suspend the machine once nobody has used it for a while.

The machine counts as in use while any of these holds:
  - an input device (controller, keyboard, mouse, remote, Steam Input's
    virtual devices) delivered an event within the idle window
  - a PipeWire stream of a seat user is running (something is playing or
    recording; a paused player's stream is idle or suspended)
  - a logind sleep or idle inhibitor is held in block mode
    (`systemd-inhibit --what=sleep sleep infinity` keeps it awake by hand)
  - someone is logged in remotely (ssh)

Anything keeping it awake counts as activity, so the idle window starts over
once that ends: a film that finishes gives the viewer the full window before
the screen goes dark.
"""
import glob
import json
import select
import subprocess
import sys
import time

import evdev

IDLE_SECONDS = int(sys.argv[1]) * 60
POLL_SECONDS = 15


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


def remote_login(sessions_now):
    return any(seat == "" and cls == "user" for _u, _uid, seat, cls in sessions_now)


def seat_users(sessions_now):
    return {(user, uid) for user, uid, seat, cls in sessions_now if seat != "" and cls == "user"}


def audio_running(user, uid):
    out = run(
        "runuser", "-u", user, "--",
        "env", f"XDG_RUNTIME_DIR=/run/user/{uid}", "pw-dump",
    ).stdout
    try:
        objects = json.loads(out or "[]")
    except json.JSONDecodeError:
        return False
    for obj in objects:
        if obj.get("type") != "PipeWire:Interface:Node":
            continue
        info = obj.get("info") or {}
        media_class = (info.get("props") or {}).get("media.class", "")
        if media_class.startswith("Stream/") and info.get("state") == "running":
            return True
    return False


def sleep_inhibited():
    for what, _who, _why, mode, _uid, _pid in busctl_json("ListInhibitors"):
        if mode == "block" and {"sleep", "idle"} & set(what.split(":")):
            return True
    return False


def busy_reason():
    sessions_now = list(sessions())
    if remote_login(sessions_now):
        return "remote login"
    if sleep_inhibited():
        return "sleep inhibitor"
    for user, uid in seat_users(sessions_now):
        if audio_running(user, uid):
            return f"audio stream of {user}"
    return None


def suspend():
    print(f"idle for {IDLE_SECONDS // 60} min and nothing is playing: suspending", flush=True)
    run("systemctl", "suspend")
    # systemctl returns before the sleep starts; wait for it to begin and end
    for _ in range(30):
        time.sleep(1)
        if run("systemctl", "is-active", "--quiet", "systemd-suspend.service").returncode == 0:
            break
    while run("systemctl", "is-active", "--quiet", "systemd-suspend.service").returncode == 0:
        time.sleep(1)
    print("resumed", flush=True)


def open_devices(devices):
    for path in glob.glob("/dev/input/event*"):
        if path not in devices:
            try:
                devices[path] = evdev.InputDevice(path)
            except OSError:
                pass


def main():
    devices = {}
    last_activity = time.monotonic()
    while True:
        open_devices(devices)
        try:
            ready, _, _ = select.select(list(devices.values()), [], [], POLL_SECONDS)
        except (OSError, ValueError):
            devices.clear()
            continue
        for dev in ready:
            try:
                for _event in dev.read():
                    pass
            except OSError:
                devices.pop(dev.path, None)
            last_activity = time.monotonic()
        if ready or time.monotonic() - last_activity < IDLE_SECONDS:
            continue
        reason = busy_reason()
        if reason:
            print(f"input idle but kept awake by {reason}", flush=True)
            last_activity = time.monotonic()
            continue
        suspend()
        devices.clear()
        last_activity = time.monotonic()


if __name__ == "__main__":
    main()
