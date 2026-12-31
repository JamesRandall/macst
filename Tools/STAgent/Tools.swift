#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import STKit

public protocol ToolProvider: AnyObject {
    var toolList: [[String: Any]] { get }
    func call(_ name: String, _ arguments: [String: Any]) -> [String: Any]
}

public func textResult(_ s: String) -> [String: Any] { ["content": [["type": "text", "text": s]]] }
public func errorResult(_ s: String) -> [String: Any] { ["content": [["type": "text", "text": s]], "isError": true] }
func imageResult(_ png: Data, _ text: String) -> [String: Any] {
    ["content": [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"], ["type": "text", "text": text]]]
}

public let agentInstructions = """
MacST is an Atari ST, any model from the 520ST to the Mega STE (see set_machine), with a full debugger. Type at it with type_text, hold keys, the mouse and joystick with press_keys and mouse, \
load floppies, hard discs, ST programs, archives and 68000 source with open, let it run with run, and look at it with screenshot (or read_screen, for the text on it). \
Write programs as 68000 assembler and open the .s or .asm file: it's assembled and started, with source-level debugging. The ROM is the free EmuTOS unless the user has added one of Atari's TOSes, so some commercial software won't run without one (see roms). \
Everything is exact and repeatable: keep and restore take instant snapshots, and rewind, step_back and reverse_continue go back in time. \
Addresses can be numbers, hex strings ("$FF8240", "0xFF8240"), symbols, or expressions ("a0 + 4"); the chips' registers and the system's variables are named already (_v_bas_ad is $44E). \
[x] in an expression is the long at x, w[x] the word and b[x] the byte. A stopped ST stays stopped until continue, step or run.
"""

/// The tools agents get. Most are the core's own commands, described.
public final class STTools: ToolProvider {
    typealias Args = [String: Any]
    struct Tool {
        let name: String
        let about: String
        var properties: [String: [String: Any]] = [:]
        var required: [String] = []
        let run: (STTools, Args) throws -> [String: Any]
    }

    let machine: AgentMachine

    public init(machine: AgentMachine) { self.machine = machine }

    public var toolList: [[String: Any]] {
        Self.tools.map { ["name": $0.name, "description": $0.about,
                          "inputSchema": ["type": "object", "properties": $0.properties, "required": $0.required] as [String: Any]] }
    }

    public func call(_ name: String, _ arguments: [String: Any]) -> [String: Any] {
        guard let t = Self.tools.first(where: { $0.name == name }) else { return errorResult("There's no tool called \(name).") }
        if let missing = t.required.first(where: { arguments[$0] == nil || arguments[$0] is NSNull }) { return errorResult("\(name) needs “\(missing)”.") }
        do { return try t.run(self, arguments) } catch { return errorResult(error.localizedDescription) }
    }

    // MARK: Helpers

    static func text(_ d: String) -> [String: Any] { ["type": "string", "description": d] }
    static func number(_ d: String) -> [String: Any] { ["type": "number", "description": d] }
    static func flag(_ d: String) -> [String: Any] { ["type": "boolean", "description": d] }
    static func address(_ d: String) -> [String: Any] { ["type": ["string", "integer"], "description": d + " A number, hex, a symbol or an expression."] }
    static func choice(_ d: String, _ c: [String]) -> [String: Any] { ["type": "string", "enum": c, "description": d] }
    static let keyNames: [String: Any] = ["type": "array", "items": ["type": "string", "enum": Keys.named.map(\.name) + Stick.named.map { "joy " + $0.name } + ["mouse left", "mouse right"]], "description": "Keys, joystick directions and buttons, and mouse buttons to hold, together"]

    static func hex(_ v: Any?) -> String { { let n = UInt32(truncatingIfNeeded: (v as? NSNumber)?.int64Value ?? 0); return String(format: n < 1 << 24 ? "$%06X" : "$%08X", n) }() }

    /// JSON, with addresses as people write them.
    static func pretty(_ v: Any) -> [String: Any] {
        let keys: Set = ["address", "pc", "function", "sp", "target", "base", "counter", "start", "end", "source", "destination", "dmaAddress", "basePage", "text", "data", "bss", "owner", "from", "header", "screen", "membot", "memtop", "phystop"]
        func tidy(_ v: Any, _ key: String?) -> Any {
            if let d = v as? [String: Any] { return Dictionary(uniqueKeysWithValues: d.map { ($0.key, tidy($0.value, $0.key)) }) }
            if let a = v as? [Any] { return a.map { tidy($0, key == "addresses" || key == "pointers" ? "address" : nil) } }
            if let key, keys.contains(key), let n = v as? NSNumber { return hex(n) }
            return v
        }
        let t = tidy(v, nil)
        guard JSONSerialization.isValidJSONObject(t), let d = try? JSONSerialization.data(withJSONObject: t, options: [.sortedKeys, .withoutEscapingSlashes, .prettyPrinted]) else {
            return textResult(t is NSNull ? "Done." : "\(t)")
        }
        return textResult(String(decoding: d, as: UTF8.self))
    }

    func command(_ name: String, _ a: Args = [:]) throws -> Any { try machine.use { try $0.command(name, a) } }

    /// Where it is now, in a line or two.
    func place(_ why: [String: Any]?) throws -> [String: Any] {
        let s = try machine.use { s -> String in
            let st = s.object("status")
            let d = s.list("disassemble", ["count": 1]).first ?? [:]
            let place = (st["place"] as? String).map { " (\($0))" } ?? ""
            return "\(Self.hex(st["pc"]))\(place): \(d["text"] as? String ?? "")\nframe \(st["frame"] ?? 0), \(String(format: "%.3f", st["seconds"] as? Double ?? 0)) s"
        }
        let head = (why?["text"] as? String).map { $0 + "\n" } ?? ""
        return textResult(head + s)
    }

    func run(_ seconds: Double, keys: [String]? = nil) throws -> [String: Any]? {
        let input = try keys.map { l in
            var h = Held()
            for n in l {
                let n = n.lowercased()
                if let k = Keys.code(n) { h.keys.insert(k) }
                else if n.hasPrefix("joy "), let b = Stick.named.first(where: { $0.name == n.dropFirst(4) }) { h.ports[1].insert(b.bit) }
                else if let b = ["mouse left": Stick.leftButton, "mouse right": .rightButton][n] { h.ports[0].insert(b) }
                else { throw STError("“\(n)” isn’t a key. They’re: \(Keys.named.map(\.name).joined(separator: ", ")); joy \(Stick.named.map(\.name).joined(separator: ", joy ")); mouse left, mouse right.") }
            }
            return h
        }
        return try machine.advance(seconds: min(max(seconds, 0), 600), input: input)
    }

    /// Sets a step going, and waits for it.
    func step(_ a: Args) throws -> [String: Any] {
        _ = try command("step", a)
        let why = try machine.advance(seconds: a["timeout"] as? Double ?? 10, input: nil)
        if why == nil {
            _ = try command("cancel_step")
            return try place(["text": "It hasn’t got there yet, and has been left where it is."])
        }
        return try place(why)
    }

    static func passes(_ name: String, _ about: String, _ properties: [String: [String: Any]] = [:], required: [String] = [], command: String? = nil) -> Tool {
        Tool(name: name, about: about, properties: properties, required: required) { t, a in pretty(try t.command(command ?? name, a)) }
    }

    // MARK: The tools

    static let tools: [Tool] = [
        passes("status", "What the ST's doing: where the program is, time, the discs in its drives, and what the debugger has set."),
        Tool(name: "open", about: "Load and start a file: a floppy (st, msa, stx, dim), an ST program (prg, tos, ttp, app), an archive of files (zip, lha), 68000 source (s, asm: assembled with its symbols), a saved state, or a hard disc (hd, img). Starting takes some seconds of the ST's time: run on, then look with screenshot.",
             properties: ["path": text("The file"), "start": flag("Restart the ST and start it (the default); false only puts a floppy in"), "drive": number("For a floppy: 0 is A:"),
                          "member": text("For an archive with several things in: which"), "protected": flag("For a floppy: write-protect it"), "stopAtStart": flag("For source and programs: stop at the first instruction")], required: ["path"]) { t, a in
            pretty(try t.machine.open(a["path"] as? String ?? "", a))
        },
        Tool(name: "power_cycle", about: "Switch the ST off and on again. It takes some seconds to start.") { t, _ in
            _ = try t.command("power_cycle"); return textResult("Switched off and on again.")
        },
        passes("reset", "Reset the ST, as the button on the back does."),
        Tool(name: "run", about: "Let the ST run for some emulated seconds. Says so if a breakpoint stops it first.",
             properties: ["seconds": number("How long (1)")]) { t, a in
            try t.place(try t.run(a["seconds"] as? Double ?? 1))
        },
        Tool(name: "type_text", about: "Type at the keyboard, then run on until it's all been typed and for a moment after, and give the screen's text. End a line with \\n for Return.",
             properties: ["text": text("What to type"), "after": number("Emulated seconds to run on afterwards (0.5)")], required: ["text"]) { t, a in
            _ = try t.command("type", ["text": a["text"] as? String ?? ""])
            for _ in 0..<600 {
                if let why = try t.run(0.1) { return try t.place(why) }
                if try t.machine.use({ !$0.lights.contains(.typing) }) { break }
            }
            if let why = try t.run(a["after"] as? Double ?? 0.5) { return try t.place(why) }
            return textResult(try t.machine.use { $0.screenText.trimmingCharacters(in: .newlines) })
        },
        Tool(name: "press_keys", about: "Hold keys, a joystick (joy up, joy fire) or mouse buttons (mouse left) for a time, let go, then run on for a moment.",
             properties: ["keys": keyNames, "seconds": number("How long to hold them (0.1)"), "after": number("How long to run on afterwards (0.1)")], required: ["keys"]) { t, a in
            let why = try t.run(a["seconds"] as? Double ?? 0.1, keys: a["keys"] as? [String] ?? [])
            return try t.place(try why ?? t.run(a["after"] as? Double ?? 0.1))
        },
        Tool(name: "play", about: "A sequence of keys and joystick movements in one go, for menus and games.",
             properties: ["steps": ["type": "array", "items": ["type": "object", "properties": ["keys": keyNames, "seconds": number("How long (0.1)")]] as [String: Any],
                                    "description": "In order; no keys is a wait"]], required: ["steps"]) { t, a in
            for s in a["steps"] as? [[String: Any]] ?? [] {
                if let why = try t.run(s["seconds"] as? Double ?? 0.1, keys: s["keys"] as? [String] ?? []) { return try t.place(why) }
            }
            return try t.place(try t.run(0.1))
        },
        Tool(name: "mouse", about: "Move the mouse's pointer to somewhere in the screenshot's picture, and click if asked. (Needs the system's pointer to be there; for games, use dx and dy.)",
             properties: ["x": number("Across, as in the screenshot"), "y": number("Down, as in the screenshot"), "dx": number("Or move by this much"), "dy": number("And down by this"), "click": choice("A button to click", ["left", "right"]), "clicks": number("How often (1; 2 to open things)"),
                          "drag": flag("Hold the button down on the way there")]) { t, a in
            let button = "mouse \(a["click"] as? String ?? "left")", hold = a["drag"] as? Bool == true ? [button] : nil
            if a["x"] != nil || a["y"] != nil {
                let x = (a["x"] as? NSNumber)?.doubleValue ?? 0, y = (a["y"] as? NSNumber)?.doubleValue ?? 0
                // It gets there by being moved, a frame at a time.
                for _ in 0..<25 {
                    try t.machine.use { s in let p = s.picture(), v = p.screen; s.point(x: v.x + x, y: v.y + y / p.lineHeight) }
                    if let why = try t.run(0.02, keys: hold) { return try t.place(why) }
                }
            } else {
                let dx = (a["dx"] as? NSNumber)?.doubleValue ?? 0, dy = (a["dy"] as? NSNumber)?.doubleValue ?? 0
                for _ in 0..<10 {
                    try t.machine.use { $0.mouse(dx: dx / 10, dy: dy / 10) }
                    if let why = try t.run(0.02, keys: hold) { return try t.place(why) }
                }
            }
            if a["click"] != nil, hold == nil {
                for _ in 0..<max(1, (a["clicks"] as? NSNumber)?.intValue ?? 1) {
                    if let why = try t.run(0.08, keys: [button]) ?? t.run(0.08) { return try t.place(why) }
                }
            }
            return try t.place(try t.run(0.2))
        },
        passes("ports", "What's plugged into the two ports, or change it.", ["port1": choice("Usually the mouse", PortDevice.allCases.map(\.rawValue)), "port2": choice("Usually the joystick", PortDevice.allCases.map(\.rawValue))]),
        Tool(name: "read_screen", about: "The text on the screen, as far as it can be made out. For anything else use screenshot.") { t, _ in textResult(try t.machine.use { $0.screenText.trimmingCharacters(in: .newlines) }) },
        Tool(name: "screenshot", about: "The picture on the monitor now.") { t, _ in
            let p = try t.machine.use { $0.picture() }, a = p.screen
            // Square pixels, so that places in it can be given to `mouse`.
            guard let i = p.image(of: a), let png = i.scaled(Int(a.width), Int(a.height * p.lineHeight))?.png else { return errorResult("There’s no picture.") }
            return imageResult(png, "Frame \(p.number)")
        },
        passes("disc", "What's on a floppy that's in, or do something with it.",
               ["drive": number("0 is A:"), "do": choice("What to do", ["eject", "insert", "swap", "blank", "protect", "save", "extract", "add", "write", "delete", "rename", "folder"]), "path": text("For insert: the image. For save: an ST file"), "number": number("For swap: which disc of the set, from 0"),
                "file": text("A file's path on the disc"), "to": text("For extract: where on the Mac; without it, the contents are given"), "from": ["type": "array", "items": ["type": "string"], "description": "For add: files on the Mac"], "within": text("For add: the folder to put them in"),
                "text": text("For write: what to put in the file"), "name": text("For rename: the new name"), "on": flag("For protect"), "label": text("For blank: its name")]),
        passes("hard_disc", "What's on a hard disc that's fitted, or copy a file off it.", ["number": number("Which, from 0"), "partition": number("Which, from 0"), "do": choice("What to do", ["extract"]), "file": text("A file's path on it"), "to": text("Where on the Mac; without it, the contents are given")]),
        Tool(name: "image", about: "Look into a floppy or hard disc image on the Mac that isn't in the machine, or change it.",
             properties: ["path": text("The image"), "do": choice("What to do", ["look", "extract", "add", "write", "delete", "rename", "folder"]), "partition": number("For a hard disc: which, from 0"), "file": text("A file's path on it"), "to": text("For extract: where on the Mac"),
                          "from": ["type": "array", "items": ["type": "string"], "description": "For add: files on the Mac"], "within": text("For add: the folder to put them in"), "text": text("For write: what to put in the file"), "name": text("For rename: the new name")], required: ["path"]) { _, a in pretty(try ST.command("image", a)) },
        Tool(name: "new_disc", about: "Make a new floppy image on the Mac.", properties: ["path": text("Where: an ST file"), "label": text("Its name"), "highDensity": flag("1.44 MB")], required: ["path"]) { _, a in pretty(try ST.command("new_disc", a)) },
        Tool(name: "new_hard_disc", about: "Make a new hard disc image on the Mac, formatted, with files on it if you like. Fit it with set_machine.", properties: ["path": text("Where: an HD file"), "megabytes": number("Its size"), "label": text("Its name"), "files": ["type": "array", "items": ["type": "string"], "description": "Files, folders or archives to put on it"]], required: ["path", "megabytes"]) { _, a in pretty(try ST.command("new_hard_disc", a)) },
        Tool(name: "save_discs", about: "Write what the ST has changed on its floppies and hard discs to their files. (The app does it by itself, a moment after; without a window, it has to be asked.)") { t, _ in
            let f = try t.command("save_floppies"), h = try t.command("save_hard_discs")
            return pretty(["floppies": f, "hardDiscs": h])
        },
        passes("printer_output", "What the ST has printed.", ["since": number("Only after this many characters")], command: "printer"),
        passes("machine", "The model, what's fitted to it, and where its memory is."),
        Tool(name: "roms", about: "The models, and the TOS ROMs there are for them.") { t, _ in
            pretty(["models": STModel.all.map { ["model": $0.name, "title": $0.title, "year": $0.year, "about": $0.about] as [String: Any] },
                    "roms": t.machine.roms.all.map { ["rom": $0.id, "name": $0.name, "version": String(format: "%X.%02X", $0.version >> 8, $0.version & 255), "models": $0.isBuiltIn ? STModel.all.map(\.name) : $0.models] as [String: Any] }])
        },
        Tool(name: "set_machine", about: "Change the hardware, which restarts the ST. Changing the model starts from how it was sold; what isn't given stays as it is.",
             properties: ["model": choice("Which ST", STModel.all.map(\.name)), "cpu": choice("Its processor", ["68000", "68010", "68020", "68030", "68040", "68060"]), "mhz": number("The processor's speed"), "fpu": flag("Floating point"),
                          "mono": flag("The high-resolution mono monitor, instead of the colour one"), "ntsc": flag("American: 60 Hz"), "memory": number("K of memory: 512, 1024, 2048, 2560 or 4096"), "blitter": flag("A blitter"),
                          "floppies": ["type": "array", "items": ["type": "integer"], "description": "The two drives: 0 none, 1 double density, 2 high density"], "clock": flag("A battery-backed clock"), "rom": text("A TOS from `roms`, a file's path, or empty for the best there is"),
                          "hardDiscs": ["type": "array", "items": ["type": "object", "properties": ["path": text("An image"), "readOnly": flag("Never write to it")]] as [String: Any], "description": "All the hard discs, the first to start from first"]]) { t, a in
            if let m = a["model"] as? String, !STModel.all.contains(where: { $0.name == m }) { throw STError("“\(m)” isn’t a model. They’re: \(STModel.all.map(\.name).joined(separator: ", ")).") }
            return pretty(try t.machine.setMachine(a))
        },
        passes("keep", "Take an instant snapshot of the whole ST, under a name.", ["name": text("What to call it")]),
        Tool(name: "restore", about: "Go back to a kept snapshot, exactly.", properties: ["name": text("Which")]) { t, a in
            _ = try t.command("restore", a); return try t.place(["text": "Restored."])
        },
        passes("snapshots", "The snapshots that have been kept."),
        Tool(name: "save_state", about: "Save the ST to a file.", properties: ["path": text("Where")], required: ["path"]) { t, a in
            try t.machine.use { $0.saveState() }.write(to: URL(fileURLWithPath: a["path"] as? String ?? ""))
            return textResult("Saved.")
        },
        Tool(name: "load_state", about: "Load a saved ST from a file.", properties: ["path": text("Which")], required: ["path"]) { t, a in
            let d = try Data(contentsOf: URL(fileURLWithPath: a["path"] as? String ?? ""))
            try t.machine.use { try $0.loadState(d) }
            return try t.place(["text": "Loaded."])
        },
        passes("options", "How the ST behaves.", ["fastFloppies": flag("Floppies turn faster than they should"), "separation": number("Stereo: 1 is as it was, 0 mono"), "filter": number("The filter on the sound's way out: 0 as the machine has it, 1 off"), "mutedChannels": number("A mask of the three voices, and the STE's samples (8), to silence"), "hiddenPlanes": number("A mask of bitplanes to hide")]),
        Tool(name: "pause", about: "Hold the ST still (in the app).") { t, _ in try t.machine.setRunning(false); return try t.place(["text": "Paused."]) },
        Tool(name: "continue", about: "Carry on after a breakpoint. In the app it then runs by itself; without a window, for up to `seconds`.",
             properties: ["seconds": number("How long to wait for the next breakpoint (5)")]) { t, a in
            let why = try t.machine.advance(seconds: a["seconds"] as? Double ?? 5, input: nil)
            if why == nil { try? t.machine.setRunning(true) }
            return try t.place(why ?? ["text": "Still running: nothing stopped it."])
        },
        Tool(name: "step", about: "Step the CPU: into (one instruction, or `count`), over calls, out of the subroutine, by source line, or to the next frame, scanline or interrupt.",
             properties: ["kind": choice("What to step", ["into", "over", "out", "line", "line_over", "frame", "scanline", "interrupt"]),
                          "count": number("How many (1)"), "line": number("The scanline to stop at")]) { t, a in try t.step(a) },
        Tool(name: "run_to", about: "Run until the program reaches an address.",
             properties: ["address": address("Where to stop."), "timeout": number("Emulated seconds to wait (10)")], required: ["address"]) { t, a in
            var a = a; a["kind"] = "to"; return try t.step(a)
        },
        Tool(name: "step_back", about: "Undo instructions: the ST goes back in time.", properties: ["count": number("How many (1)")]) { t, a in
            _ = try t.command("back", a); return try t.place(nil)
        },
        Tool(name: "reverse_continue", about: "Run backwards to the last time a breakpoint or watchpoint would have stopped it: who wrote this value?") { t, _ in
            let r = try t.command("reverse_continue") as? [String: Any]
            return try t.place(r?["reason"] as? [String: Any])
        },
        Tool(name: "rewind", about: "Go back some seconds (up to about a minute).", properties: ["seconds": number("How far (1)")]) { t, a in
            _ = try t.command("rewind", a); return try t.place(nil)
        },
        Tool(name: "registers", about: "The processor's registers.") { t, _ in
            let r = try t.command("registers") as? [String: Any] ?? [:]
            let long = { (k: String) in "\(k)=" + String(format: "%08X", UInt32(truncatingIfNeeded: (r[k] as? NSNumber)?.int64Value ?? 0)) }
            let row = { (l: [String]) in l.filter { r[$0] != nil }.map(long).joined(separator: " ") }
            var l = [row((0..<8).map { "d\($0)" }), row((0..<8).map { "a\($0)" }), row(["pc", "usp", "ssp", "msp", "vbr", "cacr"]),
                     "sr=\(String(format: "%04X", (r["sr"] as? NSNumber)?.intValue ?? 0)) flags=\(r["flags"] ?? "") \((r["supervisor"] as? Bool ?? false) ? "supervisor" : "user") mask=\(r["interruptMask"] ?? 0)\((r["stopped"] as? Bool ?? false) ? " stopped, waiting for an interrupt" : "")\((r["halted"] as? Bool ?? false) ? " halted: it’s crashed" : "") (\(r["model"] ?? ""))"]
            if let f = r["fp"] as? [String] { l.append(f.enumerated().map { "fp\($0)=\($1)" }.joined(separator: " ")) }
            return textResult(l.joined(separator: "\n"))
        },
        passes("set_register", "Change a register.", ["name": text("Such as d0, a7, pc or sr"), "value": address("Its new value.")], required: ["name", "value"]),
        Tool(name: "read_memory", about: "Memory, as hex and text.", properties: ["address": address("Where."), "length": number("How many bytes (128)")], required: ["address"]) { t, a in
            var a = a; a["length"] = min((a["length"] as? NSNumber)?.intValue ?? 128, 16384)
            let r = try t.command("peek", a) as? [String: Any] ?? [:]
            let at = UInt32(truncatingIfNeeded: (r["address"] as? NSNumber)?.int64Value ?? 0)
            let b = Array((r["hex"] as? String ?? "").utf8)
            let bytes = stride(from: 0, to: b.count, by: 2).compactMap { UInt8(String(decoding: b[$0..<$0 + 2], as: UTF8.self), radix: 16) }
            return textResult(stride(from: 0, to: bytes.count, by: 16).map { i in
                let row = bytes[i..<min(i + 16, bytes.count)]
                let h = row.map { String(format: "%02X", $0) }.joined(separator: " ").padding(toLength: 47, withPad: " ", startingAt: 0)
                return String(format: "%06X  ", at &+ UInt32(i)) + h + "  " + String(row.map { (32..<127).contains($0) ? Character(UnicodeScalar($0)) : "." })
            }.joined(separator: "\n"))
        },
        passes("write_memory", "Change memory: hex bytes, text, or a value of 1, 2 or 4 bytes.",
               ["address": address("Where."), "hex": text("Bytes, such as \"0A 00\""), "text": text("Text"), "value": address("A number."), "size": number("Its size: 1, 2 or 4 bytes")],
               required: ["address"], command: "poke"),
        passes("search_memory", "Find bytes, text or a value in RAM. Give an earlier search's addresses as `within` to narrow it down as the value changes.",
               ["hex": text("Bytes"), "text": text("Text"), "value": address("A number."), "size": number("1, 2 or 4 bytes"),
                "within": ["type": "array", "items": ["type": "integer"], "description": "Addresses to look at again"], "max": number("How many to list (100)")], command: "search"),
        Tool(name: "disassemble", about: "The code at an address (or where the program is).",
             properties: ["address": address("Where (PC)."), "count": number("Instructions (24)"), "before": number("Instructions before it to show too")]) { t, a in
            var a = a; if a["count"] == nil { a["count"] = 24 }
            let l = try t.command("disassemble", a) as? [[String: Any]] ?? []
            return textResult(l.map { d in
                let head = (d["symbol"] as? String).map { "\($0):\n" } ?? ""
                let mark = d["current"] as? Bool == true ? "→" : d["breakpoint"] != nil ? "●" : " "
                let note = (d["note"] as? String).map { "   ; \($0)" } ?? ""
                return "\(head)\(mark) \(hex(d["address"]).dropFirst())  \((d["hex"] as? String ?? "").padding(toLength: 24, withPad: " ", startingAt: 0))  \(d["text"] ?? "")\(note)"
            }.joined(separator: "\n"))
        },
        passes("assemble", "Assemble 68000 code at an address, and with write put it in memory. (For whole programs, use open with a .s file.)",
               ["address": address("Where it goes."), "source": text("One instruction, label or directive to a line"), "write": flag("Put it in memory")], required: ["address", "source"]),
        passes("add_breakpoint", "Stop when code runs (execute), memory is read or written (read, write, access), there's an interrupt, something goes wrong or traps (exception), or the picture gets to a line (scanline).",
               ["kind": choice("What sort (execute)", ["execute", "read", "write", "access", "interrupt", "exception", "scanline"]),
                "address": address("Where; for an interrupt its level, for an exception its vector, or 0 for any; for a scanline its number."), "length": address("Bytes to watch (1)."),
                "file": text("Or a source file…"), "line": number("…and line"),
                "condition": text("Only when this is true, such as d0 == 5 && w[a0 + 2] > 100"), "log": text("Don't stop: log this, with {expressions}"),
                "ignore": number("Let it pass this many times first")]),
        passes("breakpoints", "The breakpoints, and how often each has been met."),
        passes("update_breakpoint", "Change a breakpoint.", ["id": number("Which"), "enabled": flag("On or off"), "condition": text("A condition"), "log": text("Text to log"), "ignore": number("Times to ignore")], required: ["id"]),
        passes("delete_breakpoint", "Delete a breakpoint, or all of them.", ["id": number("Which"), "all": flag("All of them")]),
        passes("call_stack", "Who called whom to get here."),
        passes("evaluate", "Work out an expression: registers, symbols, b[a byte], w[a word], [a long], and C's operators.", ["expression": text("Such as w[a0 + 2] & $3FFF")], required: ["expression"]),
        passes("hardware", "The chips' state: beam, video, the MFP's interrupts and timers, sound, the STE's samples, blitter, disc controller, keyboard and drives."),
        Tool(name: "custom_registers", about: "The chips' registers.", properties: ["name": text("Only those with this in their names")]) { t, a in
            let n = (a["name"] as? String ?? "").uppercased()
            return textResult((try t.command("custom_registers") as? [[String: Any]] ?? []).filter { n.isEmpty || ($0["name"] as? String ?? "").uppercased().contains(n) }
                .map { "\(hex($0["address"])) \(($0["name"] as? String ?? "").padding(toLength: 22, withPad: " ", startingAt: 0)) \(String(format: ($0["size"] as? Int) == 1 ? "%02X" : "%04X", ($0["value"] as? NSNumber)?.intValue ?? 0))" }.joined(separator: "\n"))
        },
        Tool(name: "video_writes", about: "What was written to the video chip's registers in the last frame, in order: the line and clock the picture had got to, and what wrote it. It's how colour bars, split screens and opened borders are done.", properties: ["max": number("How many to list (200)")]) { t, a in
            var a = a; if a["max"] == nil { a["max"] = 200 }
            let r = try t.command("video_writes", a) as? [String: Any] ?? [:], l = r["writes"] as? [[String: Any]] ?? []
            return textResult("Frame \(r["frame"] ?? 0): \(r["total"] ?? 0) written\n" + l.map { w in
                "line \(w["line"] ?? 0), clock \(w["clock"] ?? 0): \(w["name"] ?? "") = $\(String((w["value"] as? NSNumber)?.intValue ?? 0, radix: 16, uppercase: true))  by \(hex(w["pc"])) \(w["place"] ?? "")"
            }.joined(separator: "\n"))
        },
        passes("system", "What the operating system has: the programs that are running, memory, cookies, and the vectors that have been taken."),
        passes("trace", "Record every instruction. Turn it on, run, then read the last of them with the values they made.", ["on": flag("Start or stop"), "count": number("How many to list (100)")]),
        passes("profile", "Find where the time goes, by function. Turn it on, run, then read it.", ["on": flag("Start or stop"), "clear": flag("Start again from nothing"), "max": number("How many functions (40)")]),
        passes("debug_log", "What log points have written.", ["since": number("Only lines after this number")], command: "log"),
        passes("load_symbols", "Names for addresses, from an ST program with symbols in, or lines of \"name equ address\".",
               ["path": text("The file"), "replace": flag("Forget the others")], required: ["path"]),
        passes("find_symbols", "Look symbols up by name.", ["text": text("Part of the name"), "max": number("How many (100)")]),
        passes("add_symbol", "Name an address.", ["name": text("Its name"), "address": address("Where.")], required: ["name", "address"]),
    ]
}
