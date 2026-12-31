import Foundation
import Observation
import STKit

/// What Settings remembers.
@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()
    /// Self-tests keep their settings (and files) apart from the user's.
    nonisolated static let selfTestFolder: URL? = ProcessInfo.processInfo.environment["MACST_SELFTEST"].map { URL(fileURLWithPath: $0) }
    nonisolated static var isSelfTest: Bool { selfTestFolder != nil }
    nonisolated(unsafe) static let store: UserDefaults = {
        #if os(Linux)
        guard isSelfTest else { return KeptDefaults(suiteName: nil)! }
        #else
        guard isSelfTest else { return .standard }
        #endif
        let d = UserDefaults(suiteName: "com.accidentalfish.macst.selftest")!
        d.removePersistentDomain(forName: "com.accidentalfish.macst.selftest")
        return d
    }()
    /// Application Support/MacST.
    nonisolated static let folder: URL = {
        let base = selfTestFolder?.appendingPathComponent("Support")
            ?? URL.applicationSupportDirectory.appendingPathComponent("MacST")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }()
    nonisolated static func folder(_ name: String) -> URL {
        let u = folder.appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private static func get<T>(_ key: String, _ or: T) -> T { store.object(forKey: key) as? T ?? or }
    private static func set(_ key: String, _ v: Any?) { store.set(v, forKey: key) }

    // Picture and sound
    var displayStyle = DisplayStyle(rawValue: get("displayStyle", "")) ?? .crt { didSet { Self.set("displayStyle", displayStyle.rawValue) } }
    var pictureSize = PictureSize(rawValue: get("pictureSize", "")) ?? .monitor { didSet { Self.set("pictureSize", pictureSize.rawValue) } }
    var volume = get("volume", 0.7) { didSet { Self.set("volume", volume) } }
    var muted = get("muted", false) { didSet { Self.set("muted", muted) } }
    /// How far apart the left and right are: 1 is as the STE plays them. (The YM's in the middle whatever this is.)
    var separation = get("separation", 0.7) { didSet { Self.set("separation", separation) } }
    var filter = SoundFilter(rawValue: get("filter", 0)) ?? .automatic { didSet { Self.set("filter", filter.rawValue) } }
    var driveNoises = get("driveNoises", true) { didSet { Self.set("driveNoises", driveNoises) } }

    // Running
    var fastFloppies = get("fastFloppies", false) { didSet { Self.set("fastFloppies", fastFloppies) } }
    var hurryLoading = get("hurryLoading", false) { didSet { Self.set("hurryLoading", hurryLoading) } }
    /// What's written to a floppy goes to a copy, and never to the file it came from.
    var keepOriginals = get("keepOriginals", false) { didSet { Self.set("keepOriginals", keepOriginals) } }
    var rewindEnabled = get("rewind", true) { didSet { Self.set("rewind", rewindEnabled) } }
    var pauseInBackground = get("pauseInBackground", false) { didSet { Self.set("pauseInBackground", pauseInBackground) } }
    var servesAgents = get("servesAgents", true) { didSet { Self.set("servesAgents", servesAgents) } }
    var recent: [String] = get("recent", []) { didSet { Self.set("recent", recent) } }
    var printer = get("printer", true) { didSet { Self.set("printer", printer) } }

    // The machine: each model remembers what was last fitted to it.
    private var setups: [String: MachineSetup] = {
        guard let d = store.data(forKey: "setups") else { return [:] }
        return (try? JSONDecoder().decode([String: MachineSetup].self, from: d)) ?? [:]
    }() { didSet { Self.set("setups", try? JSONEncoder().encode(setups)) } }
    private var model = get("model", "1040stfm") { didSet { Self.set("model", model) } }
    /// The machine that's switched on when nothing else is asked for.
    var setup: MachineSetup {
        get { setup(for: model) }
        set { model = newValue.model; setups[newValue.model] = newValue }
    }
    func setup(for m: String) -> MachineSetup { setups[m] ?? STModel.named(m).asSold }
    /// Forgets a hard disc that's gone, wherever it was fitted.
    func forgetHardDisc(_ path: String) { for (k, s) in setups { setups[k]!.hardDiscs = s.hardDiscs.filter { $0.path != path } } }

    // The keyboard, mouse and joysticks
    var keyboardMode = KeyboardMode(rawValue: get("keyboardMode", "")) ?? .characters { didSet { Self.set("keyboardMode", keyboardMode.rawValue) } }
    var mouseMode = MouseMode(rawValue: get("mouseMode", "")) ?? .capture { didSet { Self.set("mouseMode", mouseMode.rawValue) } }
    var mouseSpeed = get("mouseSpeed", 1.0) { didSet { Self.set("mouseSpeed", mouseSpeed) } }
    var port1 = PortDevice(rawValue: get("port1", "")) ?? .mouse { didSet { Self.set("port1", port1.rawValue) } }
    var port2 = PortDevice(rawValue: get("port2", "")) ?? .joystick { didSet { Self.set("port2", port2.rawValue) } }
    /// The keyboard's joystick keys are the joystick.
    var keyboardJoystick = get("keyboardJoystick", false) { didSet { Self.set("keyboardJoystick", keyboardJoystick) } }
    var joystickKeys: [String: UInt16] = (get("joystickKeys", [String: Int]()) as [String: Int]).mapValues { UInt16($0) }.merging(JoystickKey.standard) { a, _ in a } {
        didSet { Self.set("joystickKeys", joystickKeys.mapValues { Int($0) }) }
    }
    var padDirections = PadDirections(rawValue: get("padDirections", "")) ?? .joystick { didSet { Self.set("padDirections", padDirections.rawValue) } }
    /// What a game controller's buttons press: the ST's names for its keys, or "joy " and a joystick's button.
    var padButtons: [String: String] = get("padButtons", PadButton.standard) { didSet { Self.set("padButtons", padButtons) } }

    func remember(_ u: URL) {
        recent = Array(([u.path] + recent.filter { $0 != u.path }).prefix(12))
    }

    // MARK: ROMs and hard discs

    /// In the app, or the source tree's when run with `swift run`.
    nonisolated static func resource(_ name: String) -> URL? {
        #if os(Linux)
        return Files.shared(name, source: "resources/" + name) ?? Files.shared(name, source: "Apps/MacST/Resources/" + name)
        #else
        if let u = Bundle.main.resourceURL?.appendingPathComponent(name), FileManager.default.fileExists(atPath: u.path) { return u }
        let top = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../").standardized
        return ["resources/\(name)", "Apps/MacST/Resources/\(name)"].map { top.appendingPathComponent($0) }.first { FileManager.default.fileExists(atPath: $0.path) }
        #endif
    }
    /// It came with the app, so it isn't to be written to.
    nonisolated static func isOurs(_ u: URL) -> Bool {
        #if os(Linux)
        return Files.installed.map { u.path.hasPrefix($0.path) } ?? false
        #else
        return u.path.hasPrefix(Bundle.main.bundlePath)
        #endif
    }
    nonisolated static let roms = ROMLibrary(folder: folder("ROMs"), builtIn: resource("roms") ?? folder)
    /// Goes up when the ROMs change.
    var romsNumber = 0
    static var hardDiscFolder: URL { folder("Hard Discs") }

    /// As the core's `options` takes them.
    var options: [String: Any] {
        ["fastFloppies": fastFloppies, "separation": separation, "filter": filter.rawValue, "printer": printer, "rewind": rewindEnabled]
    }
}

/// The ST's sound goes through a filter on its way out, which takes the edge off.
enum SoundFilter: Int, CaseIterable, Identifiable {
    case automatic, off
    var id: Self { self }
    var name: String { ["As it was", "Without it"][rawValue] }
}

/// How much of the picture's shown.
enum PictureSize: String, CaseIterable, Identifiable {
    case monitor, used, everything
    var id: Self { self }
    var name: String {
        switch self {
        case .monitor: "As a Monitor"
        case .used: "Fill the Window"
        case .everything: "With All the Edges"
        }
    }
}

enum DisplayStyle: String, CaseIterable, Identifiable {
    case sharp, smooth, crt
    var id: Self { self }
    var name: String {
        switch self {
        case .sharp: "Sharp Pixels"
        case .smooth: "Smooth"
        case .crt: "CRT"
        }
    }
}
