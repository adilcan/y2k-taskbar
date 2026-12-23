# Y2K Taskbar

An early-2000s taskbar for GNOME and macOS: glossy bar, colored start button, boxed clock and tray, etched
separators between your pinned apps, and colors you can change live.

| | |
| --- | --- |
| [**GNOME**](#gnome) | A look for Dash to Panel and ArcMenu, plus a color picker app |
| [**macOS**](#macos) | A small native app that can also hide the Dock and the menu bar |

There is no artwork from any other operating system in this repo.

## GNOME

![Taskbar with the Taskbar Colors app](docs/taskbar.png)

It is a thin layer on top of two existing extensions: [Dash to Panel](https://extensions.gnome.org/extension/1160/dash-to-panel/)
draws the bar and [ArcMenu](https://extensions.gnome.org/extension/3628/arcmenu/) is the start menu.
This repo adds the look, the separators and the color picker. All the styling is my own CSS.

### Colors

`Taskbar Colors` picks the top and bottom color of three parts: bar, start button, clock and tray.
Changes show on the taskbar right away. Seven presets are included:

![Color presets](docs/presets.png)

The same from a terminal:

```sh
taskbar-colors show                          # current colors and preset names
taskbar-colors preset lotus
taskbar-colors set start "#c061cb" "#62a0ea" # bar | start | tray, top and bottom
taskbar-colors reset
```

### Separators

A separator is a pinned launcher that the extension draws as a thin groove. Drag it like any other
icon, right-click it to unpin it.

```sh
dock-sep        # list the pinned apps, separators shown as |
dock-sep add    # pin one more at the end, then drag it into place
```

Six are installed.

### Install

Made for and tested on GNOME Shell 50 (Ubuntu 26.04, Wayland) with Dash to Panel v74 and ArcMenu v74.

1. Install [Dash to Panel](https://extensions.gnome.org/extension/1160/dash-to-panel/) and
   [ArcMenu](https://extensions.gnome.org/extension/3628/arcmenu/).
2. Run the installer. It needs Python 3 with PyGObject, GTK 4 and libadwaita
   (`python3-gi`, `gir1.2-adw-1`), and `dconf` (`dconf-cli`). No root.

   ```sh
   git clone https://github.com/adilcan/y2k-taskbar.git
   cd y2k-taskbar
   ./install.py                  # --text NAME changes the text on the start button
   ```

3. Log out and back in once.

The installer changes settings of Dash to Panel and ArcMenu, turns Ubuntu's own dock off, and leaves the
Super key on the Activities overview. Your previous settings are saved to `~/.local/state/y2k-taskbar/`
first, and `./install.py --uninstall` puts them back.

The tools go to `~/.local/bin`. If `taskbar-colors` is not found, add that folder to your `PATH`.

## macOS

`macos/` is a separate, native version: one Swift file, no dependencies, the same presets. Made for and tested
on macOS 26 with one display; it needs macOS 14 or later and the Xcode command line tools
(`xcode-select --install`).

```sh
macos/install.sh                             # builds ~/Applications/Y2K Taskbar.app
open ~/Applications/"Y2K Taskbar.app"
```

![macOS version with the start menu open](docs/macos.png)

- Start menu with search, pinned and running apps, battery, date and clock. Drag icons and separators to
  reorder them, right-click them to pin, unpin, hide or quit.
- Right-click the bar for colors, separators and three switches, all off at first: **Show menu bar icons here**,
  **Hide the menu bar** and **Hide the Dock**.
- Too many menu bar icons? Right-click one and choose **Move behind ^**: a click on the ^ shows those.
- With the Accessibility permission, which macOS asks for when you turn on the menu bar icons, their menus open above
  the bar and tiled windows end at the bar instead of behind it.
- **Normal macOS** in the start menu puts the Dock, the menu bar and your windows back. The icon in the menu bar
  returns to the taskbar. Quitting puts everything back too.

Settings are in `~/.config/y2k-taskbar/macos.json`; `"text"` is the text on the start button. To start
it at login, right-click the bar and turn on **Open at login**. To remove the app, turn that off, quit, and delete
the app and that file.

Limits: the bar is on the main display only. Beside a camera notch macOS keeps windows out of the menu bar's strip,
so that strip is covered in black. Hiding the Dock relies on private macOS functions, which an update may break.

## How it works

| File | What it does |
| --- | --- |
| `extension/extension.js` | Loader. Imports a fresh copy of `impl.js` on every enable, so code changes apply with `gnome-extensions disable` / `enable` instead of a new login. |
| `extension/impl.js` | Adds style classes to Dash to Panel's actors and draws the separators. Everything is undone on disable. |
| `extension/stylesheet.css.in` | The style, with color placeholders. Edit this one, then run `taskbar-colors apply`. |
| `bin/taskbar-colors` | Fills in the template, writes the bar's colors to Dash to Panel's settings. |
| `bin/dock-sep` | Lists and adds separators. |
| `macos/Y2KTaskbar.swift` | The whole macOS version. |

The GNOME extension reloads `stylesheet.css` whenever it changes, which is why colors update live.

The GNOME screenshots come from a throwaway session with stock apps, the macOS one from `y2k-taskbar --demo`,
which draws made-up content.

## License

[MIT](LICENSE). Not affiliated with Apple, GNOME, Ubuntu, Dash to Panel or ArcMenu.
