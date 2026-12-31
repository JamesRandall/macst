# MacST on Linux

MacST builds on Linux from the same package as on the Mac: the same core,
the same app logic, and a GNOME user interface (GTK 4 and libadwaita) in
place of SwiftUI and AppKit. It's developed on Ubuntu 26.04 (GTK 4.22,
libadwaita 1.9, SDL 3.4, GStreamer 1.28, Swift 6.4).

```sh
scripts/linux-deps.sh                        # the packages to build against (Ubuntu and Debian)
PROFILE=quick scripts/build-core.sh          # the core
swift build && .build/debug/MacST
scripts/install-linux.sh                     # builds it optimised and installs it in ~/.local (--uninstall)
```

The installed app lives in `PREFIX/lib/macst`, with `macst-mcp`,
`macst-cli`, the ROMs, its programs, the drives' sounds and its licences,
linked from `PREFIX/bin`. Its desktop entry, icon, file types and AppStream details are in
`PREFIX/share`. Swift's own libraries are linked in, so it runs without
Swift; GTK, libadwaita, SDL and GStreamer are the system's. Its files are in
`~/.local/share/MacST`, where the Mac has `~/Library/Application
Support/MacST`; states and saves are the same on both.

## Releases

When a release is published on GitHub, `.github/workflows/release-linux.yml`
runs `scripts/package-linux.sh VERSION` on Ubuntu 26.04, for Intel and Arm,
and attaches what it makes beside the Mac's disk image:

| File | For |
|---|---|
| `macst_VERSION_amd64.deb`, `_arm64.deb` | Ubuntu and Debian: apt installs what it depends on |
| `MacST-VERSION-linux-x86_64.tar.xz`, `-aarch64` | Other distributions: unpacked, `./install.sh` |

Run by hand (Actions ▸ Linux release ▸ Run workflow, with the tag), it makes
them again and replaces those attached. The script also runs here, into
`.build/releases/VERSION/linux`.

## How the code divides

| | |
|---|---|
| `core/`, `ffi/`, `cli/`, `Tools/` | Both |
| `Apps/STKit` | Both; `Linux/` has a `CGImage` of its own, a PNG encoder, LZ4 in Apple's container and the printed page in Cairo |
| `Apps/MacST/Services`, `Library`, `Audio/DriveSounds.swift`, `Debugger/DebuggerModel.swift` | The app's logic: both |
| `Apps/MacST/UI`, `Rendering`, the rest of `Debugger` | The Mac's interface |
| `Apps/MacST/Linux` | The Linux interface |
| `Apps/System` | GTK, SDL, GStreamer, Cairo and zlib, through pkg-config |

`Package.swift` picks between them by the platform it's built on. The shared
code asks for what only the platform can do through `Platform`: files to
open and save, the clipboard, pictures, the Trash. Where a type's named by
the shared code but each has its own, it goes by the same name on both:
`Renderer`, `AudioOutput`, `VideoRecorder`, `InputCenter`, `Updates`.

In `Apps/MacST/Linux`:

- `App.swift`: the application, its windows, and every command and shortcut (`Commands`), which the menus are made from.
- `GTK/`: a thin Swift layer over GTK and libadwaita. GTK owns the widgets, and a wrapper just points at one. `track { … }` runs a closure again whenever the `@Observable` state it reads changes, for as long as the widget lives.
- `Services/`: the picture (the Mac's Metal shader, in GLSL), sound and controllers (SDL), recordings (GStreamer), printing, keys, and stand-ins for the few parts of Foundation that Linux hasn't got.
- `UI/`, `Debugger/`: the windows.

## What's different from the Mac

- **Shortcuts** use Alt where the Mac uses ⌘, as Ctrl is the ST's: Alt+O, Alt+P, and so on (menu ▸ Keyboard Shortcuts). ⇧⌘ is Alt+Shift, and ⌥⌘ and ⌃⌘ are Alt+Ctrl. A few would be the desktop's, or two things at once: Mute is Alt+Shift+M, Discs is Alt+I, and ROMs is Alt+Shift+O. They're the left Alt's.
- **Keys.** Alternate is the right Alt, as the left one's for shortcuts (AltGr too, so on a keyboard that has one the ST has it). Delete is Delete, Help is Page Up, Undo is Page Down or End, and Insert is Insert. F1 to F10 are the ST's in its window; the Debugger's window has F6 to F9 for its steps. F11 is full screen, as Esc is the ST's.
- **Capturing the mouse.** An app that uses GTK can't lock the pointer on Wayland, so a captured mouse follows the pointer over the picture, hidden, rather than being held in one place. Alt+Ctrl+M captures it and lets it go (⌃⌘M on the Mac). *Follows the computer's pointer*, in Preferences, does without.
- **The toolbar** can't be rearranged. What isn't in it is in the menu.
- **Printing** is with GTK's print dialog, and the paper's drawn with Cairo.
- **Files and folders** are asked for separately, by the library, Discs and ROMs, as GTK has a dialog for each.
- **Updates.** There's no Sparkle, and nothing installs itself. Once a day the app asks GitHub for the latest release, and shows a notification if it's newer, which opens its page; Settings ▸ General turns that off. Check for Updates asks there and then.

## Testing it where no one sees

`scripts/linux-headless.sh` runs a private GNOME Shell with no screen:

```sh
scripts/linux-headless.sh macst-test &
eval "$(scripts/linux-headless.sh --env macst-test)"
SDL_AUDIODRIVER=dummy MACST_SELFTEST=/tmp/out .build/debug/MacST
```

The app goes through its own windows, with settings and files apart from
yours, and leaves a picture of each and `results.txt` in the folder.
