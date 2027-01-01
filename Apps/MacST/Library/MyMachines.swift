#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import Observation
import STKit

/// STs kept with names, to start again as they were: a folder for each,
/// with what it is (machine.json) and a picture of its screen.
@MainActor @Observable
final class MyMachines {
    static let shared = MyMachines()
    struct Entry: Identifiable, Equatable {
        let folder: URL
        var name: String, setup: MachineSetup, saved: Date
        var id: String { folder.lastPathComponent }
        @MainActor var picture: PlatformImage? { Platform.image(at: folder.appendingPathComponent("picture.png")) }
    }
    private struct File: Codable { var name: String, setup: MachineSetup, saved: Date }
    private(set) var entries: [Entry] = []
    @ObservationIgnored private let folder = AppSettings.folder("My Machines")

    init() { reload() }
    func reload() {
        let l = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        entries = l.compactMap { u in Self.read(u.appendingPathComponent("machine.json")).map { Entry(folder: u, name: $0.name, setup: $0.setup, saved: $0.saved) } }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func read(_ u: URL) -> File? { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } }
    private func write(_ f: File, _ to: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(f).write(to: to, options: .atomic)
    }

    @discardableResult
    func add(_ name: String, _ setup: MachineSetup, picture: CGImage? = nil) throws -> String {
        let id = UUID().uuidString, u = folder.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        try picture?.png?.write(to: u.appendingPathComponent("picture.png"))
        try write(File(name: name, setup: setup, saved: .now), u.appendingPathComponent("machine.json"))
        reload()
        return id
    }
    func rename(_ e: Entry, _ name: String) { attempt { try write(File(name: name, setup: e.setup, saved: e.saved), e.folder.appendingPathComponent("machine.json")) }; reload() }
    func remove(_ e: Entry) { attempt { try Platform.trash(e.folder) }; reload() }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { Platform.tell(error) } }

    func start(_ e: Entry) {
        let m = Machine.shared
        Windows.open(.console)
        m.change(to: e.setup)
        Windows.close(.welcome)
    }

    /// Asks for a name, and keeps it.
    func ask(_ s: MachineSetup) {
        Platform.ask("Save to My Machines", "\(s.info.title): \(s.summary)", "My \(s.info.title)", "Save") { [self] name in
            guard !name.isEmpty else { return }
            attempt { try add(name, s, picture: Machine.shared.setup == s ? Machine.shared.host?.published.picture.image() : nil) }
            Windows.open(.machines)
        }
    }
    func export(_ e: Entry) {
        Platform.save(as: "\(e.name).json") { [self] u in attempt { try write(File(name: e.name, setup: e.setup, saved: e.saved), u) } }
    }
    func importFile() {
        Platform.choose(["json"], "Choose a machine that MacST exported") { [self] u in
            attempt {
                guard let f = Self.read(u) else { throw STError("“\(u.lastPathComponent)” isn’t a machine that MacST exported.") }
                try add(f.name, f.setup)
            }
        }
    }
}
