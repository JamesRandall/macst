import AppKit
import STAgent
import STKit
import SwiftUI
import UniformTypeIdentifiers

/// The ST in the window: what the menus, toolbar, library and agents all
/// work.
@MainActor @Observable
final class Machine {
    static let shared = Machine()

    /// A floppy in a drive.
    struct Floppy: Equatable {
        var name: String, changed: Bool, protected: Bool
        /// Where its changes are kept.
        var file: URL?
    }

    @ObservationIgnored private(set) var host: EmulatorHost?
    /// How many times it's been switched on.
    private(set) var timesOn = 0
    private(set) var isOn = false
    /// What it is, and what's fitted to it.
    private(set) var setup = AppSettings.shared.setup
    /// The setup's one that something in the library wanted, not the user's usual.
    private(set) var isBorrowed = false
    /// What was last started.
    private(set) var program: URL?
    /// Each drive: nil for one that's empty, and none for those that aren't there.
    private(set) var floppies: [Floppy?] = [nil]
    /// The discs that came together, to swap between.
    private(set) var discSet: [String] = []
    private(set) var paused = false
    private(set) var fullSpeed = false
    /// Why the debugger stopped it, while it's stopped.
    private(set) var stopReason: String?
    private(set) var stopNumber = 0
    private(set) var recording: URL?
    @ObservationIgnored private var recorder: VideoRecorder?
    var error: String?
    /// A passing message over the picture.
    private(set) var notice: String?
    var showingTimeline = false
    var mouseCaptured = false
    private(set) var lights: Lights = []
    private(set) var hurrying = false
    private(set) var speed = 0.0
    /// Goes up when a disc is changed, by anyone.
    private(set) var mediaNumber = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var pausedByBackground = false
    @ObservationIgnored let debugger = DebuggerModel()

    nonisolated static let discTypes = ["st", "msa", "stx", "dim"], archiveTypes = ["zip", "lha", "lzh", "gz"], programTypes = ["prg", "tos", "ttp", "app", "gtp", "s", "asm"]
    nonisolated static let hardDiscTypes = ["hd", "ahd"], stateType = "macststate", romTypes = ["rom"]
    nonisolated static let gameTypes = discTypes + archiveTypes + programTypes + hardDiscTypes
    nonisolated static func canOpen(_ u: URL) -> Bool { (gameTypes + romTypes + [stateType, "img", "bin"]).contains(u.pathExtension.lowercased()) || isProgram(u) }
    /// A disc in a drive's letter.
    nonisolated static func drive(_ n: Int) -> String { n == 0 ? "A:" : "B:" }
    /// An ".img" could be anything: how big it is says which.
    nonisolated static func isHardDisc(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return hardDiscTypes.contains(e) || e == "img" && size(u) > 4 << 20
    }
    nonisolated static let romSizes = [192 << 10, 256 << 10]
    nonisolated static func isROM(_ u: URL) -> Bool {
        let e = u.pathExtension.lowercased()
        return romTypes.contains(e) || ["img", "bin"].contains(e) && romSizes.contains(size(u))
    }
    nonisolated private static func size(_ u: URL) -> Int { (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0 }
    /// Programs haven't always got something in their names to say so.
    nonisolated static func isProgram(_ u: URL) -> Bool {
        guard let f = try? FileHandle(forReadingFrom: u) else { return false }
        defer { try? f.close() }
        return (try? f.read(upToCount: 2)) == Data([0x60, 0x1A])
    }

    var title: String { program.map { GameLibrary.shared.title(for: $0) } ?? setup.info.title }

    // MARK: On and off

    /// Switches it on, if it isn't.
    @discardableResult
    func switchOn() -> EmulatorHost? {
        if let host { return host }
        do {
            let s = AppSettings.shared
            // (A hard disc that's been moved shouldn't stop everything else.)
            let gone = setup.hardDiscs.filter { !FileManager.default.fileExists(atPath: $0.path) }
            if !gone.isEmpty {
                setup.hardDiscs.removeAll { gone.contains($0) }
                error = "\(gone.map { "“\($0.name)”" }.joined(separator: " and ")) isn’t where it was, so the ST’s started without it."
            }
            let st = try ST(machine: try setup.description(roms: AppSettings.roms))
            try st.command("options", s.options)
            let h = EmulatorHost(st: st)
            h.onStop = { r, agent in Task { @MainActor in Machine.shared.stopped(r, byAgent: agent) } }
            h.onDiscsSaved = { e in Task { @MainActor in if let e { Machine.shared.error = e.localizedDescription } else { Machine.shared.refreshMedia() } } }
            h.onPrinted = { b in Task { @MainActor in PrintCentre.shared.print(b) } }
            h.setHurryLoading(s.hurryLoading)
            h.setDriveNoises(s.driveNoises)
            host = h
            fittedROM = AppSettings.roms.rom(for: setup)
            isOn = true
            timesOn += 1
            paused = false
            stopReason = nil
            applyVolume()
            InputCenter.shared.attach(h)
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in MainActor.assumeIsolated { Machine.shared.tick() } }
            AppAgent.shared.start()
            refreshMedia()
            return h
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    /// The window's closed. (What it was doing is lost, as on an ST: states are only saved when asked.)
    func switchOff() {
        guard let h = host else { return }
        if recording != nil { toggleRecording() }
        h.shutDown()
        timer?.invalidate()
        host = nil
        InputCenter.shared.attach(nil)
        (isOn, program, floppies, discSet, stopReason, notice, lights) = (false, nil, [nil], [], nil, nil, [])
        (setup, isBorrowed) = (AppSettings.shared.setup, false)
    }

    func optionsChanged() {
        let s = AppSettings.shared, o = s.options
        host?.send { _ = try? $0.command("options", o) }
        host?.setHurryLoading(s.hurryLoading)
        host?.setDriveNoises(s.driveNoises)
        InputCenter.shared.update()
    }

    /// Fits it out differently. It starts again with the same discs in.
    /// Unless it's only borrowed, it's how this model is from now on.
    func fit(_ s: MachineSetup, borrowed: Bool = false) throws {
        let d = try s.description(roms: AppSettings.roms)
        if let h = host {
            let o = AppSettings.shared.options
            try h.ask { a in try a.command("set_machine", d); try a.command("options", o) }
            fittedROM = AppSettings.roms.rom(for: s)
            InputCenter.shared.replug()
            // (The same discs are in, so that's what it starts.)
            startsFromDisc()
            if let p = program, Self.isHardDisc(p), !s.hardDiscs.contains(where: { $0.path == p.path }) { program = nil }
            resume()
            refreshMedia()
            debugger.changed(follow: true)
        }
        (setup, isBorrowed) = (s, borrowed)
        if !borrowed { AppSettings.shared.setup = s }
        InputCenter.shared.update()
    }
    /// Another machine altogether, with nothing in its drives.
    func replace(with s: MachineSetup) throws {
        _ = try s.description(roms: AppSettings.roms)
        if let h = host {
            let drives = floppies.count
            // (Ejecting them saves what's been written.)
            try h.ask { a in for d in 0..<drives { try a.command("disc", ["do": "eject", "drive": d]) } }
        }
        (program, putIn) = (nil, nil)
        try fit(s)
    }
    /// The same, for the menus: says if it can't.
    func change(to s: MachineSetup) { self.do { try replace(with: s); say(s.info.title) } }

    func applyVolume() {
        let s = AppSettings.shared
        host?.audio.setVolume(s.muted ? 0 : Float(s.volume))
    }

    private func tick() {
        guard let p = host?.published else { return }
        let l = paused ? [] : p.lights
        if lights != l { lights = l }
        if hurrying != (p.hurrying && !paused) { hurrying = p.hurrying && !paused }
        let v = paused ? 0 : (p.speed * 20).rounded() / 20
        if speed != v { speed = v }
    }

    private func `do`(_ body: () throws -> Void) {
        do { try body() } catch { self.error = error.localizedDescription }
    }

    func say(_ s: String) {
        notice = s
        Task { try? await Task.sleep(for: .seconds(1.8)); if notice == s { notice = nil } }
    }

    // MARK: Discs and programs

    /// Asks what's in the drives.
    func refreshMedia() {
        host?.send { a in
            let s = a.object("status")
            let l = (s["discs"] as? [Any] ?? []).compactMap { d -> Floppy?? in
                if let d = d as? [String: Any] {
                    return .some(Floppy(name: d["name"] as? String ?? "", changed: d["changed"] as? Bool ?? false, protected: d["protected"] as? Bool ?? false, file: (d["file"] as? String).map { URL(fileURLWithPath: $0) }))
                }
                return d is NSNull ? .some(nil) : nil
            }
            let set = s["set"] as? [String] ?? []
            Task { @MainActor in
                let m = Machine.shared
                if m.floppies != l { m.floppies = l }
                if m.discSet != set { m.discSet = set }
                m.mediaNumber += 1
            }
        }
    }

    /// Opens a file, as a double-click or a drop does.
    func open(_ u: URL) {
        let e = u.pathExtension.lowercased()
        if Self.isROM(u) { return addROMs([u]) }
        // (People zip them.)
        if ["zip", "lha", "lzh"].contains(e), let d = try? ST.command("look", ["path": u.path]) as? [String: Any],
           d["kind"] as? String == "rom" || d["kind"] as? String == "files" && d["runs"] as? String == nil && (d["files"] as? [[String: Any]] ?? []).contains(where: { (($0["path"] as? String ?? "") as NSString).pathExtension.lowercased() == "rom" || (($0["path"] as? String ?? "") as NSString).lastPathComponent.lowercased().hasPrefix("tos") || ["img", "bin"].contains((($0["path"] as? String ?? "") as NSString).pathExtension.lowercased()) && Self.romSizes.contains($0["size"] as? Int ?? 0) }) { return addROMs([u]) }
        Windows.open(.console)
        self.do {
            if e == Self.stateType { try loadState(u); return }
            _ = try start(u)
        }
    }
    private func addROMs(_ u: [URL]) {
        Windows.open(.roms)
        Task { await ROMAdder.shared.add(u) }
    }
    /// A ROM for this model, or "" for the best there is. It's fitted when the ST next starts.
    func choose(rom: String) {
        setup.rom = rom
        if !isBorrowed { AppSettings.shared.setup = setup }
    }
    /// The one it was switched on with.
    private(set) var fittedROM: ROMLibrary.ROM?
    /// Whether what's running has the ROM it should.
    private func hasROM(for s: MachineSetup) -> Bool { host == nil || fittedROM?.id == AppSettings.roms.rom(for: s)?.id }

    /// Assembles it, and stops at its first instruction.
    func debug(_ u: URL) {
        Windows.open(.console)
        self.do { _ = try start(u, more: ["stopAtStart": true]) }
        Windows.open(.debugger)
    }

    /// How floppies from files are kept, for the core.
    private func keeping(_ u: URL) -> [String: Any] {
        ["copies": AppSettings.folder("Discs").path, "copy": AppSettings.shared.keepOriginals || u.path.hasPrefix(Bundle.main.bundlePath)]
    }

    /// Puts a file in and (unless told not to) starts it. Says what it was.
    @discardableResult
    func start(_ u: URL, run: Bool = true, drive: Int = 0, more: [String: Any] = [:]) throws -> Any {
        let e = u.pathExtension.lowercased()
        guard e != Self.stateType else { try loadState(u); return ["kind": "state", "name": u.lastPathComponent] }
        guard FileManager.default.isReadableFile(atPath: u.path) else { throw STError("“\(u.lastPathComponent)” can’t be read.") }
        let game = GameLibrary.shared.game(u)
        if Self.isHardDisc(u) {
            // A hard disc of its own: the machine starts from it.
            var s = game?.setup ?? AppSettings.shared.setup
            s.hardDiscs = [MachineSetup.HardDisc(path: u.path)]
            if host == nil { (setup, isBorrowed) = (s, true); guard switchOn() != nil else { throw STError(error ?? "The ST couldn’t start.") } } else { try fit(s, borrowed: true) }
            began(u, "hardDisc")
            return ["kind": "hardDisc", "name": u.lastPathComponent]
        }
        if run {
            // The machine it's kept with, or else the user's usual one again.
            let s = game?.setup ?? (isBorrowed ? AppSettings.shared.setup : setup)
            if s != setup || !hasROM(for: s) { if host == nil { (setup, isBorrowed) = (s, game?.setup != nil) } else { try fit(s, borrowed: game?.setup != nil) } }
        }
        guard let h = switchOn() else { throw STError(error ?? "The ST couldn’t start.") }
        // The first time a disc's used, it's kept as it was, in case what's written to it is regretted.
        if ["st", "msa"].contains(e), !AppSettings.shared.keepOriginals, FileManager.default.isWritableFile(atPath: u.path), !u.path.hasPrefix(AppSettings.folder.path), !u.path.hasPrefix(Bundle.main.bundlePath) {
            let b = AppSettings.folder("Original Discs").appendingPathComponent(u.lastPathComponent)
            if !FileManager.default.fileExists(atPath: b.path) { try? FileManager.default.copyItem(at: u, to: b) }
        }
        let a = more.merging(["path": u.path, "start": run, "drive": drive]) { x, _ in x }.merging(keeping(u)) { x, _ in x }
        // (The next discs of a set go in the other drives, if there are any.)
        let others = run && drive == 0 ? Array(otherDiscs(u).drop { $0 != u }.dropFirst().prefix(setup.floppies.dropFirst().prefix { $0 > 0 }.count)) : []
        let extra = others.map { keeping($0).merging(["path": $0.path, "do": "insert"]) { x, _ in x } }
        let r = try h.ask { s -> [String: Any] in
            let r = try s.command("open", a) as? [String: Any] ?? [:]
            for (i, x) in extra.enumerated() { _ = try? s.command("disc", x.merging(["drive": i + 1]) { v, _ in v }) }
            return r
        }
        if run { began(u, r["kind"] as? String ?? "") }
        AppSettings.shared.remember(u)
        NSDocumentController.shared.noteNewRecentDocumentURL(u)
        refreshMedia()
        debugger.changed()
        return r
    }
    private func began(_ u: URL, _ kind: String) {
        (program, putIn) = (u, nil)
        let g = GameLibrary.shared.played(u, kind: kind)
        // Whether the keyboard's the joystick goes with the game.
        let s = AppSettings.shared, included = Included.all.first { $0.url?.path == u.path }
        if let j = g?.joystick ?? included?.joystick, j != s.keyboardJoystick {
            s.keyboardJoystick = j
            InputCenter.shared.releaseKeys()
            if j { say("The arrow keys and the space bar are the joystick: ⌘J changes that") }
        }
        resume()
        AppSettings.shared.remember(u)
        refreshMedia()
        debugger.changed()
    }
    func setKeyboardJoystick(_ on: Bool) {
        AppSettings.shared.keyboardJoystick = on
        InputCenter.shared.releaseKeys()
        if let p = program { GameLibrary.shared.setJoystick(p, on) }
    }

    /// Puts something in without starting it, for the next disc or the save disc.
    func insert(_ u: URL, drive: Int = 0) {
        Windows.open(.console)
        self.do { _ = try start(u, run: false, drive: drive); if drive == 0 { putIn = u }; say("Put in \(GameLibrary.shared.title(for: u))") }
    }
    /// Another of the discs that came together.
    func swap(_ n: Int, drive: Int = 0) { disc(drive, ["do": "swap", "number": n]); if discSet.indices.contains(n) { say(discSet[n]) } }
    func eject(_ drive: Int) { if drive == 0 { putIn = nil }; disc(drive, ["do": "eject"]) }
    /// A disc that's been put in A: since the program was started, which is what'll start next time.
    @ObservationIgnored private var putIn: URL?
    /// It's starting again. If there's another program's disc in, that's what's running now.
    private func startsFromDisc() {
        guard let u = putIn, program.map(Self.isHardDisc) != true else { return }
        putIn = nil
        if !otherDiscs(program).contains(where: { $0.path == u.path }) { program = u }
    }
    func protect(_ drive: Int, _ on: Bool) { disc(drive, ["do": "protect", "on": on]) }
    func disc(_ drive: Int, _ a: [String: Any]) {
        guard let h = host else { return }
        self.do { _ = try h.ask { try $0.command("disc", a.merging(["drive": drive]) { x, _ in x }) } }
        refreshMedia()
    }

    static func types(_ l: [String]) -> [UTType] { l.compactMap { UTType(filenameExtension: $0) } }
    private func choose(_ types: [String]?, _ message: String) -> URL? {
        let p = NSOpenPanel()
        if let types { p.allowedContentTypes = Self.types(types) }
        p.message = message
        return p.runModal() == .OK ? p.url : nil
    }
    // (Any file can be chosen, as programs' names don't say what they are.)
    func openFile() { if let u = choose(nil, "Choose a disc, a program, or a hard disc") { open(u) } }
    func insertDisc(_ drive: Int) { if let u = choose(Self.discTypes + Self.archiveTypes, "Choose the disc for \(Self.drive(drive))") { insert(u, drive: drive) } }

    /// The discs of a game that has several files, beside this one: itself too.
    func otherDiscs(_ u: URL?) -> [URL] {
        guard let u else { return [] }
        let name = { (u: URL) in u.deletingPathExtension().lastPathComponent.replacingOccurrences(of: #"(side|disc|disk|dsk) ?([a-d]|\d+)\b"#, with: "#", options: [.regularExpression, .caseInsensitive]) }
        guard name(u).contains("#") else { return [] }
        let l = (try? FileManager.default.contentsOfDirectory(at: u.deletingLastPathComponent(), includingPropertiesForKeys: nil)) ?? []
        return l.filter { $0.pathExtension.lowercased() == u.pathExtension.lowercased() && name($0) == name(u) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    var otherDiscs: [URL] { otherDiscs(program) }

    /// A new, formatted disc, in a file.
    func newDisc(_ drive: Int) {
        let p = NSSavePanel()
        p.allowedContentTypes = Self.types(["st"])
        p.nameFieldStringValue = "My Disc.st"
        p.message = "Where the new disc’s kept"
        guard p.runModal() == .OK, let u = p.url else { return }
        self.do {
            try ST.command("new_disc", ["path": u.path, "label": u.deletingPathExtension().lastPathComponent, "highDensity": setup.floppies[drive] == 2])
            _ = try start(u, run: false, drive: drive)
            say("A new disc’s in \(Self.drive(drive))")
        }
    }

    /// The button on the back.
    func reset() { host?.send { _ = try? $0.command("reset") }; startsFromDisc(); resume(); say("Reset") }
    func powerCycle() {
        // (Another ROM's been chosen, or added.)
        if isOn, !hasROM(for: setup) { return self.do { try fit(setup, borrowed: isBorrowed); say("Off and on again, with \(fittedROM?.name ?? "another ROM")") } }
        host?.send { _ = try? $0.command("power_cycle") }; startsFromDisc(); resume(); say("Off and on again")
    }

    // MARK: Text

    /// Types what's on the clipboard.
    func paste() {
        guard let s = NSPasteboard.general.string(forType: .string), !s.isEmpty else { return }
        type(s)
    }
    func type(_ s: String) { host?.send { _ = try? $0.command("type", ["text": s]) } }
    func stopTyping() { host?.send { _ = try? $0.command("stop_typing") } }
    /// Copies the words on the screen.
    func copyText() {
        guard let h = host, let t = try? h.ask({ $0.object("screen_text")["text"] as? String ?? "" }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(t, forType: .string)
        say("Copied the text")
    }

    // MARK: Running

    func togglePause() { if paused { resume() } else { pause() } }
    func pause() { host?.isPaused = true; paused = true; debugger.changed() }
    func resume() {
        paused = false
        stopReason = nil
        host?.isPaused = false
        debugger.changed()
    }
    func toggleSpeed() { fullSpeed.toggle(); host?.isUnlimited = fullSpeed }
    /// Debuggers attached from outside, which show where it stopped themselves.
    @ObservationIgnored var debuggers = 0
    private func stopped(_ r: [String: Any], byAgent: Bool) {
        paused = true
        stopReason = r["text"] as? String ?? "Stopped"
        stopNumber += 1
        debugger.changed(follow: true)
        if r["kind"] as? String == "breakpoint", !byAgent, debuggers == 0 { Windows.open(.debugger) }
    }
    /// It was stopped or set going by someone else (an agent).
    func sync() {
        paused = host?.isPaused ?? false
        if !paused { stopReason = nil }
        refreshMedia()
        debugger.changed(follow: paused)
    }

    func background(_ away: Bool) {
        guard AppSettings.shared.pauseInBackground, isOn else { return }
        if away, !paused { pausedByBackground = true; pause() } else if !away, pausedByBackground { pausedByBackground = false; resume() }
    }

    func rewind(_ seconds: Double) {
        guard let h = host else { return }
        self.do { _ = try h.ask { try $0.command("rewind", ["seconds": seconds]) }; say("Back \(Int(seconds)) second\(seconds == 1 ? "" : "s")"); debugger.changed(follow: true) }
    }

    // MARK: States

    private static func key(_ u: URL?) -> String { u?.deletingPathExtension().lastPathComponent ?? "ST" }
    private func stateFolder(_ key: String) -> URL { AppSettings.folder("States/\(key)") }
    private func saveState(_ u: URL) throws {
        guard let h = host else { return }
        let state = try h.ask { $0.saveState() }
        // (With the ROM that's running, not just whichever's best.)
        var with = setup
        if let r = fittedROM { with.rom = r.id }
        let fitted = try JSONSerialization.jsonObject(with: JSONEncoder().encode(with))
        let info: [String: Any] = ["program": program?.path ?? "", "setup": fitted, "title": title, "date": Date().timeIntervalSince1970,
                                   "picture": h.published.picture.image()?.png?.base64EncodedString() ?? "", "state": state.count]
        // A line of JSON about it, then the state.
        var d = try JSONSerialization.data(withJSONObject: info)
        d.append(0x0A)
        d.append(state)
        try d.write(to: u, options: .atomic)
    }

    private func loadState(_ u: URL) throws {
        var d = try Data(contentsOf: u)
        var info: [String: Any] = [:]
        // (The tools' states haven't got the line in front.)
        if d.first == UInt8(ascii: "{"), let nl = d.firstIndex(of: 0x0A) {
            info = try JSONSerialization.jsonObject(with: d[..<nl]) as? [String: Any] ?? [:]
            d = Data(d[(nl + 1)...])
        }
        if let f = info["setup"], var s = try? JSONDecoder().decode(MachineSetup.self, from: JSONSerialization.data(withJSONObject: f)) {
            if s.rom == AppSettings.roms.rom(for: setup)?.id { s.rom = setup.rom }
            if s != setup || !hasROM(for: s) {
                if host == nil { (setup, isBorrowed) = (s, true) } else { try fit(s, borrowed: s != setup || isBorrowed) }
            }
        }
        guard let h = switchOn() else { throw STError(error ?? "The ST couldn’t start.") }
        let state = d
        try h.ask { try $0.loadState(state) }
        putIn = nil
        if let p = info["program"] as? String { program = p.isEmpty ? nil : URL(fileURLWithPath: p) }
        InputCenter.shared.replug()
        refreshMedia()
        debugger.changed(follow: true)
    }

    func quickURL(_ slot: Int) -> URL { stateFolder(Self.key(program)).appendingPathComponent("Quick \(slot).\(Self.stateType)") }
    func quickSave(_ slot: Int = 1) { self.do { try saveState(quickURL(slot)); say("Saved\(slot > 1 ? " in slot \(slot)" : "")") } }
    func quickLoad(_ slot: Int = 1) {
        guard FileManager.default.fileExists(atPath: quickURL(slot).path) else { return say("Nothing’s been saved\(slot > 1 ? " in slot \(slot)" : "") yet") }
        self.do { try loadState(quickURL(slot)); say("Loaded") }
    }
    func saveStateAs() {
        let p = NSSavePanel()
        p.allowedContentTypes = Self.types([Self.stateType])
        p.nameFieldStringValue = "\(title).\(Self.stateType)"
        guard host != nil, p.runModal() == .OK, let u = p.url else { return }
        self.do { try saveState(u) }
    }
    func loadStateFrom() { if let u = choose([Self.stateType], "Choose a state") { open(u) } }

    // MARK: Pictures and movies

    private func newFile(_ kind: String, _ ext: String) -> URL {
        let f = Date.now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false).timeSeparator(.omitted)).replacingOccurrences(of: "T", with: " at ")
        let folder = AppSettings.isSelfTest ? AppSettings.folder : URL.picturesDirectory.appendingPathComponent("MacST")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(title.replacingOccurrences(of: "/", with: "-")) \(kind) \(f).\(ext)")
    }
    func screenshot() {
        guard let png = host?.published.picture.image()?.png else { return }
        let u = newFile("Screenshot", "png")
        self.do { try png.write(to: u); say("Saved to Pictures ▸ MacST") }
    }
    func copyScreenshot() {
        guard let i = host?.published.picture.image() else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: i, size: .zero)])
        say("Copied")
    }
    func toggleRecording() {
        if let r = recorder {
            host?.setRecorder(nil)
            (recorder, recording) = (nil, nil)
            Task { do { try await r.finish(); say("Saved to Pictures ▸ MacST") } catch { self.error = error.localizedDescription } }
        } else {
            self.do {
                let r = try VideoRecorder(url: newFile("Movie", "mp4"))
                (recorder, recording) = (r, r.url)
                host?.setRecorder(r)
            }
        }
    }
}

/// The app's windows, opened from anywhere.
@MainActor
enum Windows {
    enum ID: String, CaseIterable {
        case welcome, console, library, disc, configure, machines = "my-machines", printer, debugger, graphics, chips, agentSetup = "mcp-setup", agentLog = "mcp-log", whatsNew = "whats-new", roms
    }
    static var action: OpenWindowAction?
    static var dismiss: DismissWindowAction?
    static func adopt(_ open: OpenWindowAction, _ dismiss: DismissWindowAction) {
        let first = action == nil
        (action, self.dismiss) = (open, dismiss)
        if first { Task { AppDelegate.ready() } }
    }
    static func open(_ id: ID) {
        action?(id: id.rawValue)
        NSApp.activate()
    }
}
