"""Write the declared non-Steam shortcuts into every Steam account on this login.

Steam keeps non-Steam shortcuts per account in userdata/<id>/config/shortcuts.vdf
(binary VDF) and reads the file only while starting, so this runs before Steam
does. Shortcuts carrying the managed tag are replaced wholesale; everything
the user added through Steam's own UI is kept.
"""
import glob
import json
import os
import sys
import zlib

import vdf

MANAGED_TAG = "steam-tv"


def appid(exe, name):
    """Steam derives a shortcut's id from its Exe and AppName, as a signed int32."""
    crc = zlib.crc32((exe + name).encode()) | 0x80000000
    return crc - (1 << 32)


def shortcut(app):
    return {
        "appid": appid(app["Exe"], app["AppName"]),
        "AppName": app["AppName"],
        "Exe": app["Exe"],
        "StartDir": app["StartDir"],
        "icon": app["icon"],
        "ShortcutPath": "",
        "LaunchOptions": app["LaunchOptions"],
        "IsHidden": 0,
        "AllowDesktopConfig": 1,
        "AllowOverlay": 1,
        "OpenVR": 0,
        "Devkit": 0,
        "DevkitGameID": "",
        "DevkitOverrideAppID": 0,
        "LastPlayTime": 0,
        "FlatpakAppID": "",
        "tags": {"0": MANAGED_TAG},
    }


def is_managed(entry):
    return MANAGED_TAG in (entry.get("tags") or {}).values()


def sync(path, apps):
    try:
        with open(path, "rb") as f:
            data = vdf.binary_loads(f.read())
    except FileNotFoundError:
        data = {}
    existing = list((data.get("shortcuts") or {}).values())
    kept = [e for e in existing if not is_managed(e)]
    merged = kept + [shortcut(a) for a in apps]
    out = {"shortcuts": {str(i): e for i, e in enumerate(merged)}}
    tmp = path + ".steam-tv.tmp"
    with open(tmp, "wb") as f:
        f.write(vdf.binary_dumps(out))
    os.replace(tmp, path)
    print(f"{path}: {len(apps)} managed + {len(kept)} user shortcuts")


def main():
    with open(sys.argv[1]) as f:
        apps = json.load(f)
    steam = os.path.expanduser("~/.local/share/Steam/userdata")
    for config_dir in sorted(glob.glob(os.path.join(steam, "*", "config"))):
        account = os.path.basename(os.path.dirname(config_dir))
        if account == "0":  # placeholder for "no account", never a real login
            continue
        sync(os.path.join(config_dir, "shortcuts.vdf"), apps)


if __name__ == "__main__":
    main()
