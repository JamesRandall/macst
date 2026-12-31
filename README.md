# MacST

Atari's STs, from the 520ST to the Mega STE, for the Mac and Linux: a native app for each in Swift (SwiftUI and Metal, or GTK 4 and libadwaita), around an emulator in Rust.

![The welcome screen](docs/welcome.jpg)

- **The machines.** 520ST, 520STFM, 1040STFM, Mega ST, 520STE, 1040STE and Mega STE, with 512 KB to 4 MB, the colour monitor or the mono one, a blitter, up to two floppy drives, and hard discs; and accelerators, up to a 68060. *Configure Machine* fits them out, and *My Machines* keeps the ones you like.
- **Discs and the rest.** ST, MSA, STX and DIM floppies, hard disc images, ZIP and LHA archives, ST programs, and 68000 source. They start themselves. Look into floppies and hard discs, drag files in and out, or make new ones from a folder or an archive.
- **The ROM.** EmuTOS, which is free, is built in. For software that wants Atari's own, add your TOS ROMs: MacST ▸ ROMs… takes files, folders, archives and sets of chips, and says what each one is.
- **The Game Library.** Your own games, each on the machine it wants, five programs written for MacST, and a list of 25 classics to look out. No commercial games are included.
- **Rewind**, save states, screenshots and movies.
- **The debugger.** Goes forwards and backwards, through 68000 or your source. Breakpoints on code, memory, interrupts, exceptions and lines of the picture, with conditions and log messages; a profiler and a trace; everything written to the video chip in a frame, where the beam had got to, and what wrote it; the MFP's interrupts and timers; the sound; TOS's programs, memory and cookies; a graphics finder.
- **Agents and editors.** An MCP server and a debug adapter, for the ST in the window or a hidden one.

![The debugger](docs/debugger.jpg)

## What it doesn't do

- There's no TT or Falcon.
- EmuTOS isn't TOS: some commercial games and demos want the real thing.
- EmuTOS finds hard discs by itself. Atari's TOS needs a driver on the disc, as it always did, and the images MacST makes haven't got one.
- MIDI and the serial port don't go anywhere, so MIDI Maze is a lonely business.
- IPF images of copy-protected discs aren't read. STX ones are.

## Building

It needs macOS 26, Xcode 26 or later and Rust.

```sh
scripts/build-app.sh          # build/MacST.app
DEV=1 scripts/build-app.sh    # quicker to build, a little slower to run
```

### On Linux

MacST is a GNOME app on Linux, with the same core, library, debugger and agent tools. Releases have a `.deb` for Ubuntu and Debian (26.04's libraries or later) and a `.tar.xz` with an installer for others, for Intel and Arm. To build it you need Swift 6.2, Rust, GTK 4 and libadwaita:

```sh
scripts/linux-deps.sh         # what it builds against
scripts/install-linux.sh      # builds it, and installs it in ~/.local
```

Shortcuts use Alt where this page has ⌘, as Ctrl is the ST's. [docs/linux.md](docs/linux.md) has the rest.

## Keys and mouse

Alternate is Option, and Delete is Forward Delete. Help is Page Up, Undo is Page Down or End, and Insert is Help. Click the picture to give the ST the mouse, and press ⌃⌘M to get it back; or, in Settings, have the ST's pointer follow the Mac's. ⌘J makes the cursor keys a joystick, and game controllers just work. ⌘K configures the machine.

## Agents, and VS Code

```sh
claude mcp add macst -- /Applications/MacST.app/Contents/MacOS/macst-mcp --attach
```

*MCP ▸ Connect an AI Agent…* has this with the right path. Without `--attach`, the server has a hidden ST of its own. The VS Code extension is in [Tools/vscode](Tools/vscode).

## What's where

| | |
|---|---|
| `core` | The emulator, debugger, assembler and file formats. No clocks, threads or windows: the same input always gives the same result |
| `ffi`, `Apps/STKit` | The core for C, and that for Swift |
| `cli` | `macst-cli`, for scripts: runs things, takes pictures, looks in discs, assembles |
| `Apps/MacST` | The app; its Linux interface is in `Linux/` |
| `Apps/System` | The libraries it uses on Linux |
| `Tools/STAgent`, `Tools/macst-mcp` | The MCP server and debug adapter |
| `resources/programs` | The included programs |

## Testing

```sh
cargo test --release --workspace
swift test
python3 Tests/scripts/agents.py mcp .build/debug/macst-mcp resources/programs/Rasters.s    # and dap
MACST_SELFTEST=/tmp/test build/MacST.app/Contents/MacOS/MacST    # results.txt, and a picture of each window
```

The processor's own cases, in `core/tests/cpu.rs`, only run if `SST_DIR` and `MUSASHI_DIR` say where they are.

MacST is under the GPL. So is EmuTOS, which is by the EmuTOS development team: its licence is in [Licences](Licences/EmuTOS.txt), and its source is [with its releases](https://sourceforge.net/projects/emutos/files/emutos/1.4/).

## Licensing

This project is publicly distributed under the GNU General Public License, version 3 or later.

James Randall, as copyright holder, retains the right to distribute and license his original code under alternative terms, including incorporation into proprietary commercial products published under the Playable Things brand.

Third-party components remain subject to their respective licences. This statement does not alter the rights granted to recipients under the GNU General Public License.
