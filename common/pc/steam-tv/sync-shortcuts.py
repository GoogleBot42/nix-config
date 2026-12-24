"""Write the declared non-Steam shortcuts into every Steam account on this login.

Steam keeps non-Steam shortcuts per account in userdata/<id>/config/shortcuts.vdf
(binary VDF) and reads the file only while starting, so this runs before Steam
does. Shortcuts carrying the managed tag are replaced wholesale; everything
the user added through Steam's own UI is kept. Library artwork goes next to
it in config/grid/, named by the shortcut's unsigned id.
"""
import glob
import json
import os
import sys
import zlib

import vdf

MANAGED_TAG = "steam-tv"

# grid file suffix -> artwork file
GRID_FILES = (
    ("p", "portrait.png"),
    ("", "landscape.png"),
    ("_hero", "hero.png"),
    ("_logo", "logo.png"),
)


def unsigned_appid(exe, name):
    """Steam derives a shortcut's id from its Exe and AppName."""
    return zlib.crc32((exe + name).encode()) | 0x80000000


def appid(exe, name):
    """The same id as shortcuts.vdf stores it: a signed int32."""
    return unsigned_appid(exe, name) - (1 << 32)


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


def sync(path, apps, remove):
    try:
        with open(path, "rb") as f:
            data = vdf.binary_loads(f.read())
    except FileNotFoundError:
        data = {}
    existing = list((data.get("shortcuts") or {}).values())
    kept = [e for e in existing if not is_managed(e) and e.get("AppName") not in remove]
    merged = kept + [shortcut(a) for a in apps]
    out = {"shortcuts": {str(i): e for i, e in enumerate(merged)}}
    tmp = path + ".steam-tv.tmp"
    with open(tmp, "wb") as f:
        f.write(vdf.binary_dumps(out))
    os.replace(tmp, path)
    print(f"{path}: {len(apps)} managed + {len(kept)} user shortcuts")


def vdf_set(mapping, key, value):
    """Assign in a VDFDict: plain assignment there appends a duplicate key."""
    if key in mapping:
        mapping[(0, key)] = value
    else:
        mapping[key] = value


def sync_steam_input(path, apps):
    """Per-app Steam Input switch, as Steam's "Disable Steam Input" writes it.

    With Steam Input off, a Steam Controller keeps its desktop (mouse and
    keyboard) layout inside the app, which is what a browser needs.
    """
    try:
        with open(path, encoding="utf-8") as f:
            data = vdf.loads(f.read(), mapper=vdf.VDFDict, merge_duplicate_keys=False)
    except FileNotFoundError:
        return
    store = data.setdefault("UserLocalConfigStore", vdf.VDFDict())
    app_store = store.setdefault("apps", vdf.VDFDict())
    changed = False
    for app in apps:
        entry = app_store.setdefault(str(appid(app["Exe"], app["AppName"])), vdf.VDFDict())
        wanted = str(app["SteamInput"])
        if entry.get("UseSteamControllerConfig") != wanted:
            vdf_set(entry, "UseSteamControllerConfig", wanted)
            changed = True
    if not changed:
        return
    tmp = path + ".steam-tv.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(vdf.dumps(data, pretty=True))
    os.replace(tmp, path)
    print(f"{path}: Steam Input settings updated")


def copy_if_different(src, dst):
    with open(src, "rb") as f:
        data = f.read()
    try:
        with open(dst, "rb") as f:
            if f.read() == data:
                return
    except FileNotFoundError:
        pass
    tmp = dst + ".steam-tv.tmp"
    with open(tmp, "wb") as f:
        f.write(data)
    os.replace(tmp, dst)


def sync_artwork(grid_dir, apps):
    os.makedirs(grid_dir, exist_ok=True)
    for app in apps:
        if not app["artwork"]:
            continue
        base = os.path.join(grid_dir, str(unsigned_appid(app["Exe"], app["AppName"])))
        for suffix, filename in GRID_FILES:
            copy_if_different(os.path.join(app["artwork"], filename), base + suffix + ".png")


FALLBACK_TEMPLATE = "wasd.vdf"  # Valve's "Keyboard (WASD) and Mouse", for every controller type


def desktop_template(steam_root, controller_type, layouts, aliases):
    """The desktop layout for this controller type, made available as a layout template.

    A configset entry can only name a file in controller_base/templates, so
    the layout is copied in under a steam-tv name: a layout shipped with the
    config where there is one, otherwise Valve's desktop preset from one
    directory up, for this type or for the type it borrows layouts from.
    Types with none of these get Valve's keyboard-and-mouse template.
    """
    base = os.path.join(steam_root, "controller_base")
    candidates = [
        layouts.get(controller_type),
        os.path.join(base, f"desktop_{controller_type}.vdf"),
        os.path.join(base, f"desktop_{aliases.get(controller_type, controller_type)}.vdf"),
    ]
    preset = next((p for p in candidates if p and os.path.exists(p)), None)
    if preset is None:
        return FALLBACK_TEMPLATE
    name = f"steam-tv-desktop_{controller_type}.vdf"
    copy_if_different(preset, os.path.join(steam_root, "controller_base", "templates", name))
    return name


def app_template(steam_root, controller_type, app):
    """An app's own layout for this controller type, installed as a template."""
    slug = app["AppName"].lower().replace(" ", "-")
    name = f"steam-tv-{slug}_{controller_type}.vdf"
    copy_if_different(app["Layouts"][controller_type], os.path.join(steam_root, "controller_base", "templates", name))
    return name


def drop_device_choices(config_dir, apps):
    """Forget layouts picked for a specific controller (configset_<serial>.vdf).

    Steam records a pick made while a particular controller is connected in
    that controller's own configset, which outranks the per-type one; the
    declared layout is meant to win, so those entries go.
    """
    managed = {app["AppName"].lower() for app in apps if app["Controller"] == "desktop" or app["Layouts"]}
    for path in glob.glob(os.path.join(config_dir, "configset_*.vdf")):
        name = os.path.basename(path)
        if name.startswith("configset_controller_") or name == "configset_Awaiting_Logon.vdf":
            continue
        with open(path, encoding="utf-8") as f:
            data = vdf.loads(f.read(), mapper=vdf.VDFDict, merge_duplicate_keys=False)
        entries = data.get("controller_config")
        if entries is None:
            continue
        stale = [key for key in entries if key in managed]
        if not stale:
            continue
        for key in stale:
            del entries[key]
        tmp = path + ".steam-tv.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(vdf.dumps(data, pretty=True))
        os.replace(tmp, path)
        print(f"{path}: dropped per-controller picks for {', '.join(stale)}")


def sync_layouts(config_dir, apps, controller_types, layouts, aliases, steam_root):
    """Per-controller-type layout choice for each app, as Steam's layout picker records it.

    Steam keys non-Steam shortcuts by their lowercased name. Apps wanting the
    desktop layout get Valve's preset; the rest keep whatever is chosen in Steam.
    """
    os.makedirs(config_dir, exist_ok=True)
    for controller_type in controller_types:
        path = os.path.join(config_dir, f"configset_controller_{controller_type}.vdf")
        try:
            with open(path, encoding="utf-8") as f:
                data = vdf.loads(f.read(), mapper=vdf.VDFDict, merge_duplicate_keys=False)
        except FileNotFoundError:
            data = vdf.VDFDict()
        entries = data.setdefault("controller_config", vdf.VDFDict())
        changed = False
        for app in apps:
            key = app["AppName"].lower()
            if controller_type in app["Layouts"]:
                template = app_template(steam_root, controller_type, app)
            elif app["Controller"] == "desktop":
                template = desktop_template(steam_root, controller_type, layouts, aliases)
            else:
                continue
            current = entries.get(key)
            if current is not None and dict(current) == {"template": template}:
                continue
            vdf_set(entries, key, vdf.VDFDict([("template", template)]))
            changed = True
        if not changed:
            continue
        tmp = path + ".steam-tv.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(vdf.dumps(data, pretty=True))
        os.replace(tmp, path)
        print(f"{path}: desktop layout set")
    drop_device_choices(config_dir, apps)


def child(mapping, key):
    """The section stored under key, whatever case Steam wrote it in."""
    for existing in mapping:
        if existing.lower() == key.lower():
            return mapping[existing]
    mapping[key] = vdf.VDFDict()
    return mapping[key]


def disable_idle_suspend(path):
    """Turn off Steam's own "sleep when idle", as its settings page writes it.

    Steam measures idleness by the clock, so after a sleep longer than its
    timeout it asks for another suspend the moment the machine resumes.
    """
    try:
        with open(path, encoding="utf-8") as f:
            data = vdf.loads(f.read(), mapper=vdf.VDFDict, merge_duplicate_keys=False)
    except FileNotFoundError:
        return
    system = data
    for key in ("InstallConfigStore", "Software", "Valve", "Steam", "system"):
        system = child(system, key)
    if system.get("IdleSuspendACSeconds") == "0":
        return
    vdf_set(system, "IdleSuspendACSeconds", "0")
    tmp = path + ".steam-tv.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        f.write(vdf.dumps(data, pretty=True))
    os.replace(tmp, path)
    print(f"{path}: idle suspend disabled")


def main():
    with open(sys.argv[1]) as f:
        declared = json.load(f)
    apps = declared["shortcuts"]
    remove = set(declared["remove"])
    steam_root = os.path.expanduser("~/.local/share/Steam")
    disable_idle_suspend(os.path.join(steam_root, "config", "config.vdf"))
    for config_dir in sorted(glob.glob(os.path.join(steam_root, "userdata", "*", "config"))):
        account = os.path.basename(os.path.dirname(config_dir))
        if account == "0":  # placeholder for "no account", never a real login
            continue
        sync(os.path.join(config_dir, "shortcuts.vdf"), apps, remove)
        sync_artwork(os.path.join(config_dir, "grid"), apps)
        sync_steam_input(os.path.join(config_dir, "localconfig.vdf"), apps)
        sync_layouts(
            os.path.join(steam_root, "steamapps", "common", "Steam Controller Configs", account, "config"),
            apps, declared["controllerTypes"], declared["desktopLayouts"], declared["desktopPresetAliases"], steam_root,
        )


if __name__ == "__main__":
    main()
