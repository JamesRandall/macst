# MacST: ST debugger

Debug 68000 programs from VS Code, running in [MacST](../../README.md)'s window.

Open a `.s` or `.asm` file and press F5: MacST assembles it, with its includes, and starts it. Or with a configuration like this in `launch.json`:

```json
{ "type": "macst", "request": "launch", "name": "Run", "program": "${workspaceFolder}/main.s", "machine": { "model": "1040ste" } }
```

To debug something built by another assembler or a compiler, make `program` the ST program (or a floppy with it on). Names come from the symbols in it, or from the file in `symbols`. `"request": "attach"` joins whatever's running in the window.

There are breakpoints on lines, labels, instructions and data, with conditions, counts and log messages; stepping back and running backwards, over the last minute; registers (which you can change), the chips, memory and disassembly. What the program prints is in the Debug Console.

To install it from here: `npx @vscode/vsce package` in this folder, then *Install from VSIX…* in VS Code.
