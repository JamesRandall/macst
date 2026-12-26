import STKit
import Foundation
import Testing
@testable import STAgent

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let spare = FileManager.default.temporaryDirectory.appendingPathComponent("MacSTTests-\(ProcessInfo.processInfo.processIdentifier)")

private func tools(_ s: MachineSetup = MachineSetup()) throws -> STTools {
    try FileManager.default.createDirectory(at: spare, withIntermediateDirectories: true)
    return STTools(machine: try HeadlessMachine(setup: s, roms: ROMLibrary(folder: spare, builtIn: root.appendingPathComponent("resources/roms"))))
}
private func text(_ r: [String: Any]) -> String {
    (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
}

@Test func everyToolHasAGoodSchema() throws {
    let l = try tools().toolList
    #expect(Set(l.map { $0["name"] as! String }).count == l.count)
    #expect(JSONSerialization.isValidJSONObject(l))
    for t in l {
        let s = t["inputSchema"] as! [String: Any], p = s["properties"] as! [String: Any]
        for r in s["required"] as! [String] { #expect(p[r] != nil, "\(t["name"]!) requires \(r)") }
    }
}

@Test func debugsAProgram() throws {
    let t = try tools()
    #expect(text(t.call("run", ["seconds": 2])).contains("frame"))
    // (With the system's interrupts off, as this is where it was.)
    #expect(t.call("assemble", ["address": "$40000", "source": "main: moveq #0,d3\nloop: addq.l #1,d3\n bra.s loop", "write": true])["isError"] == nil)
    _ = t.call("add_symbol", ["name": "loop", "address": 0x40002])
    _ = t.call("set_register", ["name": "sr", "value": "$2700"])
    _ = t.call("set_register", ["name": "pc", "value": "$40000"])
    _ = t.call("add_breakpoint", ["address": "loop", "condition": "d3 == 9"])
    #expect(text(t.call("continue", [:])).contains("loop"))
    #expect(text(t.call("evaluate", ["expression": "d3"])).contains("\"value\" : 9"))
    #expect(text(t.call("disassemble", ["count": 1])).contains("→ 040002"))
    #expect(t.call("step_back", ["count": 2])["isError"] == nil)
    #expect(text(t.call("evaluate", ["expression": "d3"])).contains("\"value\" : 8"))
    #expect(text(t.call("registers", [:])).contains("d3=00000008"))
    #expect(text(t.call("custom_registers", ["name": "COLOR0"])).contains("$FF8240"))
    let shot = (t.call("screenshot", [:])["content"] as! [[String: Any]])[0]
    #expect(Data(base64Encoded: shot["data"] as! String)!.starts(with: [0x89, 0x50, 0x4E, 0x47]))
}

@Test func changesTheMachineAndItsDiscs() throws {
    let t = try tools()
    let hard = spare.appendingPathComponent("Test.hd").path, floppy = spare.appendingPathComponent("Test.st").path
    #expect(t.call("new_hard_disc", ["path": hard, "megabytes": 10, "label": "Work", "files": [#filePath]])["isError"] == nil)
    let r = text(t.call("set_machine", ["model": "megaste", "cpu": "68030", "mhz": 40, "memory": 4096, "hardDiscs": [["path": hard]]]))
    #expect(r.contains("68030") && r.contains("megaste"), "\(r.prefix(300))")
    #expect(text(t.call("hard_disc", ["number": 0])).contains("TOOLTEST.SWI"))
    #expect(t.call("new_disc", ["path": floppy, "label": "Mine"])["isError"] == nil)
    #expect(t.call("open", ["path": floppy, "start": false])["isError"] == nil)
    #expect(t.call("disc", ["drive": 0, "do": "write", "file": "Note", "text": "Hello"])["isError"] == nil)
    #expect(t.call("save_discs", [:])["isError"] == nil)
    #expect(text(t.call("image", ["path": floppy])).contains("NOTE"))
    #expect(text(t.call("roms", [:])).contains("emutos"))
}

@Test func mistakesAreExplained() throws {
    let t = try tools()
    for (n, a) in [("nope", [:]), ("press_keys", ["keys": ["triangle"]]), ("open", [:]), ("open", ["path": "/nowhere.st"]), ("evaluate", ["expression": "1 +"]), ("set_machine", ["model": "falcon"]), ("set_machine", ["rom": "nothing.img"])] as [(String, [String: Any])] {
        let r = t.call(n, a)
        #expect(r["isError"] as? Bool == true && !text(r).isEmpty, "\(n)")
    }
}

@Test func setupsKeepAndChange() throws {
    var s = STModel.named("1040ste").asSold
    s.memory = 4096
    #expect(try JSONDecoder().decode(MachineSetup.self, from: JSONEncoder().encode(s)) == s)
    #expect(s.changed(by: ["model": "520st"]).memory == 512)
    #expect(s.changed(by: ["cpu": "68040"]).memory == 4096)
    #expect(STModel.all.count == 7)
}
