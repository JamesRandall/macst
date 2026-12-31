import Foundation

/// A model as Atari sold it.
public struct STModel: Identifiable, Sendable {
    public let name: String, title: String, year: Int, about: String
    /// The versions of TOS that suit it, best first: 0x104 is 1.04.
    public let tos: [Int]
    public let asSold: MachineSetup
    public var id: String { name }
    /// Such as "1040 STE".
    public var short: String { title.replacingOccurrences(of: "Atari ", with: "") }

    public static let all: [STModel] = ((try? ST.command("models")) as? [[String: Any]] ?? []).compactMap { m in
        guard let n = m["name"] as? String, let c = m["config"] as? [String: Any] else { return nil }
        return STModel(name: n, title: m["title"] as? String ?? n, year: m["year"] as? Int ?? 0, about: m["about"] as? String ?? "", tos: (m["tos"] as? [String] ?? []).compactMap { Int($0.replacingOccurrences(of: ".", with: ""), radix: 16) }, asSold: MachineSetup(c))
    }.sorted { order($0.name) < order($1.name) }
    private static func order(_ n: String) -> Int { ["520st", "520stfm", "1040stfm", "megast", "520ste", "1040ste", "megaste"].firstIndex(of: n) ?? 99 }
    public static func named(_ n: String) -> STModel { all.first { $0.name == n } ?? all.first { $0.name == "1040stfm" } ?? all[0] }

    /// Has the STE's chips: more colours, scrolling and sampled sound.
    public var isSTE: Bool { name.hasSuffix("ste") }
}

/// A particular machine: a model, what's fitted to it, its ROM and its hard discs.
public struct MachineSetup: Codable, Equatable, Sendable {
    public struct HardDisc: Codable, Equatable, Sendable, Hashable {
        public var path: String
        public var readOnly = false
        public init(path: String, readOnly: Bool = false) { (self.path, self.readOnly) = (path, readOnly) }
        public var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    }
    public var model = "1040stfm"
    public var cpu = "68000"
    public var mhz = 8.0
    public var fpu = false
    public var ntsc = false
    /// The mono monitor, which only does high resolution, rather than a colour one, which can't.
    public var mono = false
    /// K.
    public var memory = 1024
    public var blitter = false
    /// Each drive: 0 there isn't one, 1 double density, 2 high density.
    public var floppies = [1, 0]
    public var clock = true
    /// A ROM's file name in the library; empty for the best there is for the model; "emutos" for the one that's built in.
    public var rom = ""
    public var hardDiscs: [HardDisc] = []

    public init() {}
    /// From the core's description, or an agent's.
    public init(_ d: [String: Any]) { apply(d) }
    public mutating func apply(_ d: [String: Any]) {
        if let v = d["model"] as? String { model = v }
        if let v = d["cpu"] as? String { cpu = v }
        if let v = (d["mhz"] as? NSNumber)?.doubleValue { mhz = v }
        if let v = d["fpu"] as? Bool { fpu = v }
        if let v = d["ntsc"] as? Bool { ntsc = v }
        if let v = d["mono"] as? Bool { mono = v }
        if let v = d["memory"] as? Int { memory = v }
        if let v = d["blitter"] as? Bool { blitter = v }
        if let v = d["floppies"] as? [Int] { floppies = Array((v + [0, 0]).prefix(2)) }
        if let v = d["clock"] as? Bool { clock = v }
        if let v = d["rom"] as? String { rom = v }
        if let v = d["hardDiscs"] as? [Any] {
            hardDiscs = v.compactMap { h in
                if let p = h as? String { return HardDisc(path: p) }
                let h = h as? [String: Any]
                return (h?["path"] as? String).map { HardDisc(path: $0, readOnly: h?["readOnly"] as? Bool ?? false) }
            }
        }
    }
    /// This with something changed; a different model comes as it was sold, but for its hard discs.
    public func changed(by d: [String: Any]) -> MachineSetup {
        var s = self
        if let m = d["model"] as? String, m != model { s = STModel.named(m).asSold; s.model = m; s.hardDiscs = hardDiscs; s.rom = "" }
        s.apply(d)
        return s
    }

    /// As the core takes it. The hard discs' paths have to be real.
    public func description(roms: ROMLibrary) throws -> [String: Any] {
        guard let r = roms.choose(self) else { throw STError("The TOS ROM “\(rom)” isn’t in the ROM library any more.") }
        var d: [String: Any] = ["model": model, "cpu": cpu, "mhz": mhz, "fpu": fpu, "ntsc": ntsc, "mono": mono, "memory": memory, "blitter": blitter, "floppies": floppies, "clock": clock, "rom": r.path]
        for h in hardDiscs where !FileManager.default.fileExists(atPath: h.path) { throw STError("The hard disc “\(h.name)” isn’t where it was, in \((h.path as NSString).deletingLastPathComponent).") }
        d["hardDiscs"] = hardDiscs.map { ["path": $0.path, "readOnly": $0.readOnly] as [String: Any] }
        return d
    }

    public var info: STModel { .named(model) }
    public static func size(_ k: Int) -> String { k < 1024 ? "\(k)K" : k % 1024 == 0 ? "\(k / 1024) MB" : "\((Double(k) / 1024).formatted(.number.precision(.fractionLength(1)))) MB" }
    public var speed: String { "\(mhz.formatted(.number.precision(.fractionLength(0...1)))) MHz" }
    /// Such as "1 MB · 68000, 8 MHz · colour".
    public var summary: String { "\(Self.size(memory)) · \(cpu), \(speed) · \(mono ? "mono" : ntsc ? "colour, 60 Hz" : "colour")" }
}

/// The TOS ROMs there are: the user's own, in a folder, and EmuTOS, which comes with MacST.
public final class ROMLibrary: @unchecked Sendable {
    public struct ROM: Identifiable, Sendable, Equatable {
        public let url: URL, name: String, version: Int, country: String, date: String, models: [String], crc: UInt32, size: Int, known: Bool
        /// Its file's name; "emutos" for the one that's built in.
        public let id: String
        public var isBuiltIn: Bool { id == "emutos" }
        /// TOS 1.00 to 1.04 are for the machines before the STE, and won't work in one; the later ones will in anything.
        public func works(in m: STModel) -> Bool { isBuiltIn || version >= 0x106 || !m.isSTE }
        public func suits(_ m: STModel) -> Bool { isBuiltIn || works(in: m) && (models.contains(m.name) || m.tos.contains(version)) }
        /// (Of those there are, only the American keyboard's laid out much as the British one is.)
        public var isAmerican: Bool { country == "US" }
        fileprivate init?(_ u: URL, id: String? = nil) {
            guard let d = (try? ST.command("rom", ["path": u.path])) as? [String: Any] else { return nil }
            (url, self.id) = (u, id ?? u.lastPathComponent)
            (name, version, country, date) = (d["name"] as? String ?? "", d["number"] as? Int ?? 0, d["country"] as? String ?? "", d["date"] as? String ?? "")
            (models, size, crc) = (d["models"] as? [String] ?? [], d["size"] as? Int ?? 0, UInt32(d["crc"] as? Int ?? 0))
            known = d["known"] as? Bool ?? false
            guard version > 0, version < 0x300 else { return nil }
        }
    }
    public let folder: URL
    /// EmuTOS: a small one that goes where the first STs' ROMs do, and a bigger one for the STEs, each British and American.
    private let small: [ROM], big: [ROM]
    private let lock = NSLock()
    private var known: [ROM] = []

    /// `builtIn` has etos192uk.img and the rest.
    public init(folder: URL, builtIn: URL) {
        self.folder = folder
        small = ["uk", "us"].compactMap { ROM(builtIn.appendingPathComponent("etos192\($0).img"), id: "emutos") }
        big = ["uk", "us"].compactMap { ROM(builtIn.appendingPathComponent("etos256\($0).img"), id: "emutos") }
        reload()
    }
    public func reload() {
        let l = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        let r = l.compactMap { ROM($0) }.sorted { ($0.version, $0.country, $0.id) < ($1.version, $1.country, $1.id) }
        lock.withLock { known = r }
    }
    private func builtIn(for s: MachineSetup) -> ROM? {
        let l = s.info.isSTE ? big : small
        return s.ntsc ? l.last : l.first
    }
    /// The user's own, then EmuTOS.
    public var all: [ROM] { lock.withLock { known } + [small.first].compactMap(\.self) }

    /// The one that'd be used if none was chosen.
    public func best(for s: MachineSetup) -> ROM? {
        let l = lock.withLock { known }.filter { $0.works(in: s.info) }
        for v in s.info.tos {
            let c = l.filter { $0.version == v }
            // (An American machine's more likely to have an American ROM.)
            if let r = c.first(where: { $0.isAmerican == s.ntsc }) ?? c.first { return r }
        }
        return builtIn(for: s)
    }
    public func rom(for s: MachineSetup) -> ROM? {
        if s.rom.isEmpty { return best(for: s) }
        return s.rom == "emutos" ? builtIn(for: s) : lock.withLock { known }.first { $0.id == s.rom }
    }
    func choose(_ s: MachineSetup) -> URL? {
        // (An agent can give a path.)
        s.rom.hasPrefix("/") ? URL(fileURLWithPath: s.rom) : rom(for: s)?.url
    }

    /// What came of adding some.
    public struct Report: Sendable {
        public struct Found: Identifiable, Sendable { public let id: String, name: String, origin: String, had: Bool, known: Bool }
        public struct Rejected: Identifiable, Sendable { public let name: String, why: String; public var id: String { name + why } }
        public var found: [Found] = [], rejected: [Rejected] = []
        public var summary: String {
            let new = found.filter { !$0.had }.count
            if found.isEmpty { return "No ROMs found" }
            if new == 0 { return found.count == 1 ? "You already have this ROM" : "You already have these ROMs" }
            return new == 1 ? "Added 1 ROM" : "Added \(new) ROMs"
        }
    }
    /// Finds ROMs in files, folders and archives, and copies them in.
    public func add(_ urls: [URL]) -> Report {
        var r = Report()
        do {
            let d = try ST.command("add_roms", ["paths": urls.map(\.path), "folder": folder.path]) as? [String: Any] ?? [:]
            r.found = (d["found"] as? [[String: Any]] ?? []).map { f in
                Report.Found(id: f["file"] as? String ?? "", name: f["name"] as? String ?? "", origin: f["origin"] as? String ?? "", had: f["had"] as? Bool ?? false, known: f["known"] as? Bool ?? false)
            }
            r.rejected = (d["rejected"] as? [[String: Any]] ?? []).map { Report.Rejected(name: $0["name"] as? String ?? "", why: $0["why"] as? String ?? "") }
        } catch { r.rejected = [Report.Rejected(name: "They couldn’t be added", why: error.localizedDescription)] }
        reload()
        return r
    }
    /// Into the Trash.
    public func remove(_ r: ROM) throws {
        guard !r.isBuiltIn else { return }
        #if os(Linux)
        try Self.trash(r.url)
        #else
        try FileManager.default.trashItem(at: r.url, resultingItemURL: nil)
        #endif
        reload()
    }
    #if os(Linux)
    /// The app says how: Foundation doesn't know where the Trash is here.
    nonisolated(unsafe) public static var trash: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }
    #endif
}
