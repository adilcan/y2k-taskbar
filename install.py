#!/usr/bin/env python3
"""Install the Y2K taskbar for the current user (no root needed).

  ./install.py                 install or update
  ./install.py --text NAME     text on the start button (default: your distribution's id, e.g. "ubuntu")
  ./install.py --uninstall     remove it and put your previous panel and menu settings back

Dash to Panel and ArcMenu must be installed first (https://extensions.gnome.org).
Their current settings are saved to ~/.local/state/y2k-taskbar/ on the first install.
"""
import argparse
import ast
import json
import platform
import shutil
import subprocess
import sys
from pathlib import Path

HOME = Path.home()
REPO = Path(__file__).resolve().parent
UUID = "y2k-taskbar@lotus"
DTP, ARC, DOCK = "dash-to-panel@jderose9.github.com", "arcmenu@arcmenu.com", "ubuntu-dock@ubuntu.com"
EXT_DIRS = (HOME / ".local/share/gnome-shell/extensions", Path("/usr/share/gnome-shell/extensions"))
EXT = EXT_DIRS[0] / UUID
BIN = HOME / ".local/bin"
APPS = HOME / ".local/share/applications"
ICONS = HOME / ".local/share/icons/y2k-taskbar"
STATE = HOME / ".local/state/y2k-taskbar"
BACKUP = STATE / "before-install.json"
SEPARATORS = 6
DCONF = {DTP: "/org/gnome/shell/extensions/dash-to-panel/", ARC: "/org/gnome/shell/extensions/arcmenu/"}

ELEMENTS = [("showAppsButton", False, "stackedTL"), ("activitiesButton", False, "stackedTL"),
            ("leftBox", True, "stackedTL"), ("taskbar", True, "stackedTL"), ("centerBox", True, "stackedBR"),
            ("rightBox", True, "stackedBR"), ("systemMenu", True, "stackedBR"), ("dateMenu", True, "stackedBR"),
            ("desktopButton", True, "stackedBR")]

# layout only: the bar's own colors are written by taskbar-colors
PANEL = {
    "multi-monitors": "false",
    "panel-size": "40",
    "global-border-radius": "0",
    "appicon-margin": "2",
    "appicon-padding": "4",
    "showdesktop-button-width": "12",
    "dot-color-override": "true",
    "dot-color-unfocused-different": "true",
    "dot-style-unfocused": "'DOTS'",
    **{f"dot-color-{i}": "'#a9c8ff'" for i in range(1, 5)},
    **{f"dot-color-unfocused-{i}": "'#7f9fdc'" for i in range(1, 5)},
    "focus-highlight-opacity": "45",
    "highlight-appicon-hover-background-color": "'rgba(255,255,255,0.14)'",
    "highlight-appicon-hover-border-radius": "4",
    "highlight-appicon-pressed-background-color": "'rgba(0,0,0,0.25)'",
    "trans-use-border": "true",
    "trans-border-use-custom-color": "true",
    "trans-border-width": "1",
}
MENU = {
    "menu-button-appearance": "'Icon_Text'",
    "menu-button-icon": "'start-here-symbolic'",
    "menu-button-icon-size": "22",
    # Super keeps opening the Activities overview
    "arcmenu-hotkey": "[]",
    "arcmenu-hotkey-overlay-key-enabled": "false",
}


def run(*cmd, **kw):
    return subprocess.run(cmd, check=True, text=True, capture_output=True, **kw).stdout


def ext_dir(uuid):
    return next((d / uuid for d in EXT_DIRS if (d / uuid).is_dir()), None)


def gset(uuid, schema, key, value):
    r = subprocess.run(["gsettings", "--schemadir", str(ext_dir(uuid) / "schemas"), "set", schema, key, value],
                       text=True, capture_output=True)
    if r.returncode:   # a key another version of the extension does not have
        print(f"  skipped {key}: {r.stderr.strip()}")


def shell_list(key):
    return list(ast.literal_eval(run("gsettings", "get", "org.gnome.shell", key).strip().removeprefix("@as ")))


def set_shell_list(key, val):
    if val != shell_list(key):
        run("gsettings", "set", "org.gnome.shell", key, str(val))


def member(key, uuid, on):
    cur = shell_list(key)
    if on and uuid not in cur:
        set_shell_list(key, cur + [uuid])
    elif not on and uuid in cur:
        set_shell_list(key, [u for u in cur if u != uuid])


def backup():
    if BACKUP.exists():
        return
    STATE.mkdir(parents=True, exist_ok=True)
    BACKUP.write_text(json.dumps({
        "dconf": {p: run("dconf", "dump", p) for p in DCONF.values()},
        "enabled": shell_list("enabled-extensions"),
        "disabled": shell_list("disabled-extensions"),
    }, indent=1))
    print(f"saved your current settings to {BACKUP}")


def distro():
    try:
        return platform.freedesktop_os_release().get("ID", "start")
    except OSError:
        return "start"


def install(text):
    missing = [u for u in (DTP, ARC) if not ext_dir(u)]
    if missing:
        sys.exit("Install these first from https://extensions.gnome.org:\n  " + "\n  ".join(missing))
    update = BACKUP.exists()
    backup()

    EXT.mkdir(parents=True, exist_ok=True)
    for f in (REPO / "extension").iterdir():
        shutil.copy(f, EXT / f.name)
    for d in (BIN, APPS, ICONS):
        d.mkdir(parents=True, exist_ok=True)
    for f in ("taskbar-colors", "dock-sep"):
        shutil.copy(REPO / "bin" / f, BIN / f)
    shutil.copy(REPO / "icons/dock-sep.png", ICONS / "dock-sep.png")
    for i in range(1, SEPARATORS + 1):
        (APPS / f"lotus-dock-sep-{i}.desktop").write_text(f"""[Desktop Entry]
Type=Application
Name=Separator {i}
Comment=Taskbar separator: drag it between icons, right-click to unpin
Exec=true
Icon={ICONS}/dock-sep.png
NoDisplay=true
StartupNotify=false
""")

    schema = "org.gnome.shell.extensions."
    for k, v in PANEL.items():
        gset(DTP, schema + "dash-to-panel", k, v)
    row = [{"element": e, "visible": v, "position": p} for e, v, p in ELEMENTS]
    gset(DTP, schema + "dash-to-panel", "panel-element-positions", f"'{json.dumps({'0': row, '1': row})}'")
    for k, v in MENU.items():
        gset(ARC, schema + "arcmenu", k, v)
    if text or not update:   # an update keeps the text you chose
        gset(ARC, schema + "arcmenu", "menu-button-text", json.dumps(text or distro()))

    run(str(BIN / "taskbar-colors"), "setup")
    run(str(BIN / "taskbar-colors"), "apply")

    member("enabled-extensions", DOCK, False)
    member("disabled-extensions", DOCK, True)
    for u in (DTP, ARC, UUID):
        member("disabled-extensions", u, False)
        member("enabled-extensions", u, True)
    print("Installed. Log out and back in once, so GNOME Shell sees the new extension.\n"
          "Colors: open “Taskbar Colors” from the menu. Separators: dock-sep add")


def uninstall():
    old = json.loads(BACKUP.read_text()) if BACKUP.exists() else None
    member("enabled-extensions", UUID, False)
    set_shell_list("favorite-apps", [a for a in shell_list("favorite-apps") if not a.startswith("lotus-dock-sep-")])
    if old:
        for path, dump in old["dconf"].items():
            run("dconf", "reset", "-f", path)
            if dump.strip():
                run("dconf", "load", path, input=dump)
        for u in (DTP, ARC, DOCK):
            member("enabled-extensions", u, u in old["enabled"])
            member("disabled-extensions", u, u in old["disabled"])
    shutil.rmtree(EXT, ignore_errors=True)
    shutil.rmtree(ICONS, ignore_errors=True)
    for f in [BIN / "taskbar-colors", BIN / "dock-sep", APPS / "taskbar-colors.desktop",
              HOME / ".config/taskbar-colors.json", BACKUP,
              *(APPS / f"lotus-dock-sep-{i}.desktop" for i in range(1, SEPARATORS + 1))]:
        f.unlink(missing_ok=True)
    print("Removed. " + ("Your previous panel and menu settings are back." if old else "No saved settings to restore."))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--text", help="text on the start button")
    ap.add_argument("--uninstall", action="store_true")
    a = ap.parse_args()
    if a.uninstall:
        return uninstall()
    install(a.text)


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as e:
        sys.exit(f"{' '.join(e.cmd[:4])}…: {e.stderr.strip()}")
