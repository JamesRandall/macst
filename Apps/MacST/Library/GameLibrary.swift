import AppKit
import STKit
import SwiftUI

/// A disc or program of the user's own.
struct Game: Identifiable, Codable, Equatable {
    var id = UUID()
    var path: String
    var title: String
    /// What it is: disc, hardDisc, files, program or source.
    var kind = ""
    /// The machine it's always played on, if that isn't the usual one.
    var setup: MachineSetup?
    /// Whether the keyboard was the joystick, last time.
    var joystick: Bool?
    var added = Date()
    var lastPlayed: Date?
    var url: URL { URL(fileURLWithPath: path) }
    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    var classic: Classic? { Classic.matching(title: title) }
    var kindName: String {
        switch kind {
        case "disc": "Floppy disc"
        case "hardDisc": "Hard disc"
        case "files", "program": "Program"
        case "source": "Source"
        default: ""
        }
    }
}

/// A program that comes with MacST.
struct Included: Identifiable {
    let file: String, title: String, detail: String, about: String, hue: Double
    var id: String { file }
    var url: URL? { AppSettings.resource("programs/\(file)") }
    /// Whether the keyboard should be the joystick.
    var joystick = false
    static let all: [Included] = [
        .init(file: "Rasters.s", title: "Rasters", detail: "Demo · 68000", about: "Colour bars, a scroller on a wave and a tune: what the processor, timer B and the Yamaha do when they’re pushed. Open it in the debugger to see how.", hue: 0.07),
        .init(file: "Meteors.s", title: "Meteors", detail: "Game · 68000", about: "Dodge and shoot, with the joystick.", hue: 0.62, joystick: true),
        .init(file: "Bounce.s", title: "Bounce", detail: "Demo · 68000", about: "A ball, turning and bouncing, as a rival machine was first shown to the world with one.", hue: 0.0),
        .init(file: "Prelude.s", title: "Prelude", detail: "Music · 68000", about: "Bach’s Prelude in C, the first of the Well-Tempered Clavier, on the ST’s three voices, with the notes drawn as they’re played.", hue: 0.8),
        .init(file: "Lines.s", title: "Lines", detail: "GEM · 68000", about: "A window of its own, opened by asking the system nicely. Drag it, size it, close it.", hue: 0.36),
    ]
}

/// The user's games. It only knows about files they've shown it: nothing's
/// downloaded.
@MainActor @Observable
final class GameLibrary {
    static let shared = GameLibrary()
    private(set) var games: [Game] = []
    private(set) var adding = false
    @ObservationIgnored private let file = AppSettings.folder.appendingPathComponent("Library.json")
    @ObservationIgnored private let covers = AppSettings.folder("Covers")
    @ObservationIgnored private var coverCache: [UUID: NSImage] = [:]

    init() {
        if let d = try? Data(contentsOf: file), let g = try? JSONDecoder().decode([Game].self, from: d) { games = g }
    }
    private func save() { try? JSONEncoder().encode(games).write(to: file, options: .atomic) }

    /// "Lemmings_v1.0 (1991)(Psygnosis)(Disk 1 of 2)" is Lemmings (Disk 1 of 2).
    nonisolated static func tidy(_ name: String) -> String {
        var s = name.replacingOccurrences(of: "_", with: " ")
        let disc = s.range(of: #"\((disc|disk|side|tape|part) ?([a-d]|\d+)\b[^)]*\)"#, options: [.regularExpression, .caseInsensitive]).map { String(s[$0]) }
        s = s.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #" v\d+(\.\d+)*\w?\b"#, with: "", options: .regularExpression)
        // "Legend, The" is The Legend.
        s = s.replacingOccurrences(of: #"^(.*), (The|A|An)\b(.*)$"#, with: "$2 $1$3", options: .regularExpression)
        if s == s.lowercased(), !s.contains(" ") { s = s.replacingOccurrences(of: "-", with: " ") }
        if s == s.lowercased() { s = s.capitalized }
        s = s.trimmingCharacters(in: .whitespaces)
        return (s.isEmpty ? name : s) + (disc.map { " " + $0 } ?? "")
    }

    nonisolated private static func read(_ u: URL) -> Game? {
        guard let d = try? ST.command("look", ["path": u.path]) as? [String: Any] else { return nil }
        let kind = d["kind"] as? String ?? "", name = u.deletingPathExtension().lastPathComponent
        guard !["rom", "state"].contains(kind) else { return nil }
        var g = Game(path: u.path, title: tidy(name), kind: kind)
        g.setup = suited(name)
        return g
    }
    /// The machine a file's name says it's for, as collections' names do: "(STE)" or "(Mono)".
    nonisolated static func suited(_ name: String) -> MachineSetup? {
        let has = { (w: String) in name.range(of: "\\b\(w)\\b", options: [.regularExpression, .caseInsensitive]) != nil }
        if has("STE") { return STModel.named("1040ste").asSold }
        if has("mono") || has("high res") { var s = STModel.named("1040stfm").asSold; s.mono = true; return s }
        return nil
    }

    nonisolated private static func files(in urls: [URL]) -> [URL] {
        var found: [URL] = []
        for u in urls {
            var dir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &dir) else { continue }
            if dir.boolValue {
                let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                // (In a folder, source is as likely to be part of something bigger, and only the first disc of a game's wanted.)
                while let f = e?.nextObject() as? URL { if !["s", "asm"].contains(f.pathExtension.lowercased()), !isLaterDisc(f) { found.append(f) } }
            } else { found.append(u) }
        }
        return found.filter { Machine.gameTypes.contains($0.pathExtension.lowercased()) || $0.pathExtension.lowercased() == "img" && !Machine.isROM($0) || Machine.isProgram($0) }
    }
    nonisolated static func isLaterDisc(_ u: URL) -> Bool {
        u.lastPathComponent.range(of: #"\b(disc|disk|dsk|side)[ _]?([2-9]|1\d|[b-d])\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Adds files, or everything in folders.
    func add(_ urls: [URL]) async -> Int {
        adding = true
        defer { adding = false }
        let known = Set(games.map(\.path))
        let new = await Task.detached { Self.files(in: urls).filter { !known.contains($0.path) }.compactMap(Self.read) }.value
        games += new
        games.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        save()
        return new.count
    }

    func remove(_ g: Game) { games.removeAll { $0.id == g.id }; setCover(g, nil); save() }
    func rename(_ g: Game, _ title: String) { change(g.id) { $0.title = title } }
    private func change(_ id: UUID, _ f: (inout Game) -> Void) {
        guard let i = games.firstIndex(where: { $0.id == id }) else { return }
        f(&games[i])
        save()
    }

    func game(_ u: URL) -> Game? { games.first { $0.path == u.path } }
    func setSetup(_ g: Game, _ s: MachineSetup?) { change(g.id) { $0.setup = s } }
    func setJoystick(_ u: URL, _ on: Bool) { if let g = game(u) { change(g.id) { $0.joystick = on } } }

    @discardableResult
    func played(_ u: URL, kind: String) -> Game? {
        // (What comes with the app has its own shelf.)
        guard !Included.all.contains(where: { $0.url?.path == u.path }) else { return nil }
        if !games.contains(where: { $0.path == u.path }) {
            var g = Game(path: u.path, title: Self.tidy(u.deletingPathExtension().lastPathComponent), kind: kind)
            g.setup = Self.suited(u.lastPathComponent)
            games.append(g)
            games.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
        if let g = game(u) { change(g.id) { $0.lastPlayed = .now } }
        return game(u)
    }
    func title(for u: URL) -> String { games.first { $0.path == u.path }?.title ?? Self.tidy(u.deletingPathExtension().lastPathComponent) }
    func owned(_ c: Classic) -> Game? { games.first { $0.classic?.id == c.id && $0.exists } }
    var recent: [Game] { games.filter { $0.lastPlayed != nil && $0.exists }.sorted { $0.lastPlayed! > $1.lastPlayed! } }

    // MARK: Covers

    private func coverURL(_ g: Game) -> URL { covers.appendingPathComponent("\(g.id).png") }
    /// Their own picture, or one beside the file with its name (or "cover").
    func cover(_ g: Game) -> NSImage? {
        if let c = coverCache[g.id] { return c }
        let folder = g.url.deletingLastPathComponent(), name = g.url.deletingPathExtension().lastPathComponent
        let places = [coverURL(g)] + ["png", "jpg", "jpeg"].flatMap { [folder.appendingPathComponent("\(name).\($0)"), folder.appendingPathComponent("cover.\($0)")] }
        guard let i = places.lazy.compactMap({ NSImage(contentsOf: $0) }).first else { return nil }
        coverCache[g.id] = i
        return i
    }
    func setCover(_ g: Game, _ i: NSImage?) {
        coverCache[g.id] = i
        if let i, let t = i.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: coverURL(g)) } else { try? FileManager.default.removeItem(at: coverURL(g)) }
        games = games
    }
}
