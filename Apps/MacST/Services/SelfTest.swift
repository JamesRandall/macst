import AppKit
import STKit
import SwiftUI

/// With MACST_SELFTEST set to a folder, the app goes through its own
/// windows, saves a picture of each there, writes results.txt, and quits.
/// Its settings and files are its own.
@MainActor
enum SelfTest {
    private static var lines: [String] = []
    private static var folder: URL { AppSettings.selfTestFolder! }

    private static func check(_ what: String, _ ok: Bool, _ detail: String = "") {
        lines.append("\(ok ? "pass" : "FAIL")  \(what)\(detail.isEmpty ? "" : "  (\(detail))")")
        try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("results.txt"), atomically: true, encoding: .utf8)
    }
    private static func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
    private static func until(_ s: Double, _ f: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(s)
        while Date() < end { if f() { return true }; await wait(0.05) }
        return f()
    }
    private static func screen() -> String { (try? Machine.shared.host?.ask { $0.screenText }) ?? "" }

    private static func shoot(_ id: Windows.ID, _ name: String? = nil) {
        guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(id.rawValue) == true && $0.isVisible }), let v = w.contentView?.superview ?? w.contentView,
              let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return check("window \(id.rawValue)", false) }
        v.cacheDisplay(in: v.bounds, to: r)
        // Metal's picture isn't in that, so it's drawn again where it goes.
        if id == .console, let tv = television(in: v), let i = tv.renderer?.image(width: Int(tv.bounds.width * 2), height: Int(tv.bounds.height * 2)) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
            var f = tv.convert(tv.safeAreaRect, to: v)
            if v.isFlipped { f.origin.y = v.bounds.height - f.maxY }
            NSGraphicsContext.current?.cgContext.draw(i, in: f)
            NSGraphicsContext.restoreGraphicsState()
        }
        try? r.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name ?? id.rawValue).png"))
        check("window \(name ?? id.rawValue)", true, "\(Int(w.frame.width))x\(Int(w.frame.height))")
    }
    private static func television(in v: NSView) -> ScreenMTKView? {
        v as? ScreenMTKView ?? v.subviews.lazy.compactMap { television(in: $0) }.first
    }

    /// A view that's not in a window of the app's own just now.
    private static func shoot(_ view: some View, _ name: String, _ width: Double, _ height: Double) async {
        let w = NSWindow(contentRect: CGRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(nsColor: .windowBackgroundColor)))
        w.orderFront(nil)
        await wait(0.6)
        if let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
            v.cacheDisplay(in: v.bounds, to: r)
            try? r.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
        }
        w.close()
    }

    /// A state from further on is somewhere to go at once, not time to wait for.
    private static func loadsLaterStates(_ h: EmulatorHost) async {
        let hz = UInt64(h.published.hz)
        guard let (late, then) = try? h.ask({ s -> (Data, UInt64) in
            let early = s.saveState(), end = s.now + 5 * hz
            while s.now < end { _ = s.run(clocks: hz / 50) }
            let late = (s.saveState(), s.now)
            try s.loadState(early)
            return late
        }) else { return check("keeps a state from further on", false) }
        await wait(0.3)
        try? h.ask { try $0.loadState(late) }
        check("goes on at once from a later state", await until(1) { h.published.now > then + hz / 5 }, "\((Double(h.published.now) - Double(then)) / Double(hz)) s on")
    }

    static func start() {
        Task {
            await run()
            check("finished", true)
            NSApp.terminate(nil)
        }
    }

    /// Reads lines, answers them, and prints them.
    private static let echo = """
    \tsection main,code
    start:\tpea hello
    \tmove.w #9,-(sp)
    \ttrap #1
    \taddq.l #6,sp
    .ask:\tmove.b #78,line
    \tpea line
    \tmove.w #10,-(sp)
    \ttrap #1
    \taddq.l #6,sp
    \tlea line+2,a3
    \tmoveq #0,d3
    \tmove.b line+1,d3
    \tclr.b (a3,d3.w)
    \tpea said
    \tmove.w #9,-(sp)
    \ttrap #1
    \taddq.l #6,sp
    \tpea (a3)
    \tmove.w #9,-(sp)
    \ttrap #1
    \taddq.l #6,sp
    \tpea next
    \tmove.w #9,-(sp)
    \ttrap #1
    \taddq.l #6,sp
    .p:\tmoveq #0,d0
    \tmove.b (a3)+,d0
    \tbeq.s .done
    \tbsr.s print
    \tbra.s .p
    .done:\tmoveq #13,d0
    \tbsr.s print
    \tmoveq #10,d0
    \tbsr.s print
    \tbra.s .ask
    print:\tmove.w d0,-(sp)
    \tmove.w #5,-(sp)
    \ttrap #1
    \taddq.l #4,sp
    \trts
    hello:\tdc.b "Hello!",13,10,0
    said:\tdc.b 13,10,"Said ",0
    next:\tdc.b 13,10,0
    line:\tds.b 84
    \tend
    """

    /// A key, by way of the menus and the window, as from the keyboard.
    private static func send(_ code: Int, _ character: Int, shift: Bool = false, to id: Windows.ID, down: Bool = true, queued: Bool = false) {
        guard let w = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(id.rawValue) == true && $0.isVisible }) else { return check("there's a window for the key", false, id.rawValue) }
        if !w.isKeyWindow { w.makeKeyAndOrderFront(nil) }
        let c = String(UnicodeScalar(UInt32(character))!)
        if let e = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: shift ? [.function, .shift] : .function, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: UInt16(code)) { if queued { NSApp.postEvent(e, atStart: false) } else { NSApp.sendEvent(e) } }
    }
    private static let functionKeys = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109]
    /// All that aren't the Mac's own belong to the ST.
    private static func functionKeysWork() async {
        NSApp.activate()
        Windows.open(.console)
        await wait(0.5)
        var lost: [String] = []
        for (i, code) in functionKeys.enumerated() {
            send(code, NSF1FunctionKey + i, to: .console)
            if !InputCenter.shared.pressed.keys.contains(UInt8(0x3B + i)) { lost.append("F\(i + 1)") }
            send(code, NSF1FunctionKey + i, to: .console, down: false)
        }
        check("F1 to F10 are the ST's", lost.isEmpty && Machine.shared.stopReason == nil, "lost \(lost)")
        // (macOS adds Start Dictation, for the microphone key, and Emoji & Symbols, for the globe.)
        func plain(_ m: NSMenu) -> [String] { m.items.filter { ![Selector(("startDictation:")), #selector(NSApplication.orderFrontCharacterPalette(_:))].contains($0.action) }.flatMap { i in (i.submenu.map(plain) ?? []) + (i.keyEquivalent.isEmpty || !i.keyEquivalentModifierMask.isDisjoint(with: [.command, .function]) ? [] : [i.title]) } }
        let taken = NSApp.mainMenu.map(plain) ?? []
        check("no menu takes a key without Command", taken.isEmpty, "\(taken)")
    }

    /// The screen that's in the window now.
    private static var television: Renderer? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Windows.ID.console.rawValue) == true && $0.isVisible }?.contentView.flatMap { television(in: $0) }?.renderer
    }
    private static func shown() -> Data? { television?.image(width: 330, height: 250)?.dataProvider?.data as Data? }
    /// (A picture can be asked for even when the window's stopped drawing them.)
    private static func isDrawing() async -> (ok: Bool, detail: String) {
        guard let r = television else { return (false, "no screen") }
        let n = r.draws
        await wait(1)
        return (r === television && r.draws - n > 20, "\(r.draws - n) a second")
    }
    /// Closing the window and starting something else: it's the new machine that's to be seen.
    private static func reopens() async {
        let m = Machine.shared
        guard let u = AppSettings.resource("programs")?.appendingPathComponent("Rasters.s") else { return check("Rasters is included", false) }
        for turn in 1...2 {
            m.open(u)
            _ = await until(20) { m.program == u && !m.hurrying && (m.host?.published.seconds ?? 0) > 6 }
            await wait(1)
            let d = await isDrawing()
            check("the window's drawn, opening \(turn)", d.ok, d.detail)
            check("with what's running", await until(15) { Set((shown() ?? Data()).prefix(80000)).count > 60 })
            guard turn == 1 else { break }
            NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(Windows.ID.console.rawValue) == true && $0.isVisible }?.performClose(nil)
            check("closing the window switches off", await until(3) { !m.isOn })
            await wait(0.5)
        }
        m.reset()
        await wait(0.3)
        let a = shown()
        check("and resetting shows", a != nil && Set(a!.prefix(40000)).count < 40, "\(a.map { Set($0.prefix(40000)).count } ?? 0) values")
    }

    /// Fills the screen with red, for good.
    private static let red = """
    \tsection main,code
    \tclr.l -(sp)
    \tmove.w #32,-(sp)
    \ttrap #1
    \tmove.w #$2700,sr
    .on:\tlea $ffff8240.w,a0
    \tmoveq #15,d0
    .c:\tmove.w #$700,(a0)+
    \tdbra d0,.c
    \tbra.s .on
    \tend
    """
    private static func isRed() -> Bool { middle() == 0x0000FF }
    private static func middle() -> UInt32 {
        guard let p = Machine.shared.host?.published.picture, p.rows > 200 else { return 0 }
        return p.pixels[p.rows / 2 * p.width + p.width / 2] & 0xFFFFFF
    }

    /// Adding a ROM: one that only makes the screen green, in a ZIP.
    private static func roms() async {
        let m = Machine.shared, d = folder.appendingPathComponent("ROMs to add")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var b = Data(count: 196_608)
        // (TOS 1.4's header, and two instructions: a colour, and round again.)
        b.replaceSubrange(0..<12, with: [0x60, 0x2E, 0x01, 0x04, 0x00, 0xFC, 0x00, 0x30, 0x00, 0xFC, 0x00, 0x00])
        b.replaceSubrange(24..<30, with: [0x04, 0x06, 0x19, 0x89, 0x00, 0x07])
        b.replaceSubrange(0x30..<0x38, with: [0x31, 0xFC, 0x00, 0x70, 0x82, 0x40, 0x60, 0xF8])
        try? b.write(to: d.appendingPathComponent("green.img"))
        let zip = Process()
        (zip.executableURL, zip.arguments, zip.currentDirectoryURL) = (URL(fileURLWithPath: "/usr/bin/zip"), ["-q", "Green.zip", "green.img"], d)
        try? zip.run(); zip.waitUntilExit()
        m.change(to: MachineSetup())
        _ = m.switchOn()
        check("starts with EmuTOS", m.fittedROM?.isBuiltIn == true)
        await wait(1)
        m.quickSave()
        m.open(d.appendingPathComponent("Green.zip"))
        check("adds a ROM from a ZIP", await until(5) { ROMAdder.shared.report?.found.count == 1 }, "\(ROMAdder.shared.report?.rejected.map(\.why) ?? []) \(m.error ?? "")")
        await wait(1)
        shoot(.roms)
        check("the best there is now", AppSettings.roms.rom(for: m.setup)?.version == 0x104, AppSettings.roms.rom(for: m.setup)?.name ?? "")
        check("but not until it's restarted", m.fittedROM?.isBuiltIn == true)
        m.powerCycle()
        check("it runs", await until(5) { middle() == 0x00FF00 }, String(middle(), radix: 16))
        m.quickLoad()
        check("a state brings back its own ROM", m.fittedROM?.isBuiltIn == true && m.error == nil, m.error ?? "")
        m.change(to: MachineSetup())
        m.choose(rom: "emutos")
        m.powerCycle()
        check("EmuTOS can still be chosen", m.fittedROM?.isBuiltIn == true)
        m.choose(rom: "")
        for r in AppSettings.roms.all where !r.isBuiltIn { try? AppSettings.roms.remove(r) }
        ROMAdder.shared.clear()
        AppSettings.shared.romsNumber += 1
        check("and removed", AppSettings.roms.rom(for: m.setup)?.isBuiltIn == true)
        m.switchOff()
        Windows.dismiss?(id: "roms")
    }

    /// One program after another: each has to have the screen, and its name on the window.
    private static func turns() async {
        let m = Machine.shared
        let u = folder.appendingPathComponent("Red.s")
        try? red.write(to: u, atomically: true, encoding: .utf8)
        guard let rasters = Included.all.first?.url else { return check("Rasters is there", false) }
        // Rasters is left when it's been going for a good while by its own clock.
        m.open(rasters)
        m.host?.isUnlimited = true
        check("runs for a minute", await until(30) { (m.host?.published.seconds ?? 0) > 60 })
        m.host?.isUnlimited = false
        m.quickSave()
        m.switchOff()
        m.open(u)
        check("another program has the screen", await until(20) { isRed() })
        m.open(rasters)
        check("starts from the beginning", await until(2) { m.host?.published.lights.contains(.starting) == true })
        m.quickLoad()
        await wait(0.7)
        let t = m.host?.published.seconds ?? 0
        await wait(1)
        let went = (m.host?.published.seconds ?? 0) - t
        check("goes on after loading a state", t > 60 && went > 0.7 && went < 1.5, "\(went) s in 1 s, at \(t)")
        check("the last program's picture has gone", !isRed())
        // The same for a disc, which there's nothing to wait for on.
        let blank = folder.appendingPathComponent("Blank.st")
        _ = try? ST.command("new_disc", ["path": blank.path, "label": "Blank"])
        m.open(blank)
        m.host?.isUnlimited = true
        check("a disc runs for a minute", await until(30) { (m.host?.published.seconds ?? 0) > 60 })
        m.host?.isUnlimited = false
        m.quickSave()
        m.switchOff()
        m.open(blank)
        await wait(0.5)
        check("a disc starts from the beginning", (m.host?.published.seconds ?? 99) < 30, "\(m.host?.published.seconds ?? 0)")
        m.quickLoad()
        await wait(0.7)
        let t2 = m.host?.published.seconds ?? 0
        await wait(1)
        let went2 = (m.host?.published.seconds ?? 0) - t2
        check("a disc goes on after loading a state", t2 > 60 && went2 > 0.7 && went2 < 1.5, "\(went2) s in 1 s, at \(t2)")
        await functionKeysWork()
        await reopens()
        // A disc that's put in and started has its own name on the window.
        m.open(rasters)
        m.insert(u)
        check("a disc that's put in isn't running yet", m.program?.path == rasters.path)
        m.powerCycle()
        check("the window has the name of what's started", m.program?.path == u.path, m.title)
        check("and it starts", await until(20) { isRed() })
        m.open(rasters)
        m.insert(u)
        var other = m.setup
        other.memory = 2048
        try? m.fit(other)
        check("the same when it's fitted out differently", m.program?.path == u.path, m.title)
        m.change(to: STModel.named("520st").asSold)
        check("a new machine has nothing in it", await until(2) { m.program == nil && m.floppies.allSatisfy { $0 == nil } }, "\(m.title) \(m.floppies) \(m.error ?? "")")
        await wait(6)
        check("and doesn't start the last one's", !isRed())
        m.change(to: MachineSetup())
        m.switchOff()
    }

    private static func run() async {
        await wait(5)
        await roms()
        await turns()
        let m = Machine.shared, keys = InputCenter.shared
        check("opens", NSApp.windows.contains { $0.isVisible })
        shoot(.welcome)
        for p in Included.all { check("included: \(p.title)", p.url.flatMap { try? ST.command("look", ["path": $0.path]) } != nil) }

        // A program of its own, that's typed at.
        let source = folder.appendingPathComponent("Echo.s")
        try? echo.write(to: source, atomically: true, encoding: .utf8)
        m.open(source)
        check("switched on", await until(3) { m.isOn }, m.error ?? "")
        guard let h = m.host else { return }
        check("starts a program", await until(20) { screen().contains("Hello!") }, "\(Int(Double(h.published.now) / h.published.hz)) s of its time; \(screen().suffix(80))")
        check("at the right speed", await until(4) { abs(h.published.speed - 1) < 0.05 }, "\(h.published.speed)")
        await loadsLaterStates(h)
        for (code, c) in [(4, "h"), (34, "i")] as [(UInt16, String)] { keys.keyDown(code, characters: c, plain: c); await wait(0.07); keys.keyUp(code); await wait(0.07) }
        keys.keyDown(36, characters: "\r", plain: "\r"); await wait(0.07); keys.keyUp(36)
        check("the keyboard types", await until(3) { screen().contains("Said hi") }, screen().suffix(60).description)
        m.type("Printed by an ST\n")
        check("types text", await until(6) { screen().contains("Said Printed by an ST") }, screen().suffix(80).description)
        check("prints", await until(3) { PrintCentre.shared.pages.text(page: 0).contains("Printed by an ST") }, PrintCentre.shared.pages.text(page: 0))
        Windows.open(.printer); await wait(1); shoot(.printer)
        AppSettings.shared.keyboardJoystick = true
        keys.keyDown(126, characters: nil, plain: nil)
        check("the keyboard's joystick", keys.pressed.ports[1] == .up, "\(keys.pressed)")
        keys.releaseKeys()
        AppSettings.shared.keyboardJoystick = false

        // A disc.
        let disc = folder.appendingPathComponent("My Disc.st")
        _ = try? ST.command("new_disc", ["path": disc.path, "label": "Mine"])
        m.insert(disc)
        check("puts in a disc", await until(2) { m.floppies.first??.name == "My Disc" }, "\(m.floppies) \(m.error ?? "")")
        m.disc(0, ["do": "write", "file": "Note", "text": "Written on a disc"])
        let saved = await until(8) { ((try? ST.command("look", ["path": disc.path])) as? JSON).map { "\($0)".contains("NOTE") } ?? false }
        check("a disc's saved to its file", saved, m.error ?? "")
        Windows.open(.disc); await wait(1.2); shoot(.disc)
        // And a hard disc.
        let hard = folder.appendingPathComponent("Work.hd")
        _ = try? ST.command("new_hard_disc", ["path": hard.path, "megabytes": 20, "label": "Work", "files": [source.path]])
        var s = m.setup
        s.hardDiscs = [MachineSetup.HardDisc(path: hard.path)]
        try? m.fit(s)
        check("fits a hard disc", m.setup.hardDiscs.count == 1 && m.isOn, m.error ?? "")
        check("the discs stay in", m.floppies.first??.name == "My Disc", "\(m.floppies)")
        for t in ConfigureMachineWindow.Tab.allCases { await shoot(ConfigureMachineWindow(tab: t), "configure-\(t.rawValue)", 800, 700) }
        var draft = STModel.named("megaste").asSold
        draft.memory = 4096
        await shoot(ConfigureMachineWindow(draft: draft), "configure-restart", 800, 700)
        Windows.open(.configure); await wait(0.6); check("the window to configure it", NSApp.windows.contains { $0.isVisible && $0.title.contains("Configure") })

        // Each of the models.
        for a in STModel.all {
            m.change(to: a.asSold)
            check("the \(a.title)", m.error == nil && m.isOn && m.setup.model == a.name, m.error ?? "")
            await wait(0.3)
            let halted = m.host?.published.lights.contains(.halted) ?? true
            check("  runs", !halted && (m.host?.published.now ?? 0) > 0)
        }
        _ = try? MyMachines.shared.add("Quick Mega STE", { var s = STModel.named("megaste").asSold; (s.cpu, s.mhz, s.memory) = ("68030", 40, 4096); return s }(), picture: m.host?.published.picture.image())
        _ = try? MyMachines.shared.add("The one I had", STModel.named("520stfm").asSold)
        Windows.open(.machines); await wait(1); shoot(.machines)
        await shoot(CreateMachineSheet { _ in }, "machines-create", 800, 640)
        m.change(to: MachineSetup())

        // A program from the shelf.
        guard let demo = Included.all[0].url else { return }
        m.open(demo)
        check("the demo's a picture", await until(20) { Set(m.host?.published.picture.pixels ?? []).count > 30 }, "\(Set(m.host?.published.picture.pixels ?? []).count) colours \(m.error ?? "")")
        guard let h = m.host else { return check("still on", false) }
        await wait(3)
        shoot(.console)
        AppSettings.shared.pictureSize = .everything; await wait(0.3); shoot(.console, "console-everything")
        AppSettings.shared.pictureSize = .monitor
        m.toggleSpeed(); await wait(1.5)
        check("full speed is faster", h.published.speed > 2, "\(h.published.speed)")
        m.toggleSpeed()

        m.pause()
        await wait(0.1)
        let at = h.published.now
        await wait(0.3)
        check("pauses", h.published.now == at)
        m.quickSave()
        check("saves a state", FileManager.default.fileExists(atPath: m.quickURL(1).path), m.error ?? "")
        m.resume(); await wait(1); m.pause()
        m.quickLoad()
        await wait(0.2)
        check("loads a state", m.host?.published.now == at, "\(m.host?.published.now ?? 0) and \(at) \(m.error ?? "")")
        m.resume(); await wait(2)
        let before = m.host?.published.now ?? 0
        m.rewind(1)
        await wait(0.05)
        check("rewinds", (m.host?.published.now ?? 0) < before)

        m.toggleRecording()
        await wait(1.5)
        let movie = m.recording
        m.toggleRecording()
        await wait(1.5)
        let size = movie.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int } ?? 0
        check("records a movie", size > 10_000, "\(size) bytes")
        m.screenshot()
        check("no error so far", m.error == nil, m.error ?? "")

        m.debug(demo)
        let d = m.debugger
        check("stops at the start of a program", await until(20) { m.paused && d.lines.contains { $0.current } }, m.stopReason ?? "")
        await wait(0.5)
        check("the debugger has code and source", d.lines.count > 10 && d.lines.contains { $0.file != nil }, "\(d.lines.count) lines")
        let pc = d.pc
        d.step("into")
        check("steps", await until(2) { m.paused && d.pc != pc }, hexa(d.pc))
        let next = d.pc
        await wait(0.3)
        d.goBack("back")
        check("steps back", await until(2) { d.pc == pc }, "\(hexa(d.pc)) and \(hexa(pc))")
        Windows.open(.debugger)
        await wait(0.7)
        // By their keys, which only differ by Shift, queued as the keyboard's are. (Not with the screen locked, when the app can't come to the front.)
        NSApp.activate()
        await wait(0.3)
        send(98, NSF7FunctionKey, to: .debugger, queued: true)
        check("F7 steps into", await until(2) { m.paused && d.pc == next }, "\(hexa(d.pc)) and \(hexa(next)), \(NSApp.isActive ? "in front" : "not in front")")
        await wait(0.3)
        send(98, NSF7FunctionKey, shift: true, to: .debugger, queued: true)
        check("and ⇧F7 back", await until(2) { m.paused && d.pc == pc }, "\(hexa(d.pc)) and \(hexa(pc))")
        await wait(0.3)
        let frame = m.host?.published.now ?? 0
        send(101, NSF9FunctionKey, to: .debugger)
        check("and F9 goes on a frame", await until(2) { m.paused && (m.host?.published.now ?? 0) > frame + 1000 }, "\((m.host?.published.now ?? 0) - frame) clocks")
        await wait(0.3)
        d.run("add_breakpoint", ["address": "Wave"])
        d.run("add_breakpoint", ["kind": "write", "address": "$ff8240", "condition": "d7 == 40"])
        m.resume()
        check("stops at a breakpoint", await until(4) { m.paused && d.breakpoints.contains { $0.hits > 0 } }, m.stopReason ?? "")
        await wait(0.3)
        shoot(.debugger)
        d.run("delete_breakpoint", ["all": true])
        await wait(0.3)
        check("no debugger errors", d.error == nil, d.error ?? "")
        m.resume()
        await wait(1)
        for t in ChipsWindow.Tab.allCases where t != .system { await shoot(ChipsWindow(tab: t), "chips-\(t.rawValue.lowercased())", 960, 640) }
        for w in [Windows.ID.chips, .graphics, .library, .agentSetup, .agentLog, .whatsNew] {
            Windows.open(w)
            await wait(1.2)
            shoot(w)
        }
        if let lines = Included.all.last?.url {
            m.open(lines)
            await wait(0.5)
            _ = await until(20) { !m.lights.contains(.starting) }
            await wait(2)
            shoot(.console, "console-window")
            await shoot(ChipsWindow(tab: .system), "chips-system", 960, 640)
        }
        await shoot(GameLibraryView(shelf: .included), "library-included", 980, 700)
        await shoot(GameLibraryView(shelf: .classics), "library-classics", 980, 700)
        await shoot(GeneralSettings(), "settings-general", 560, 620)
        await shoot(PictureSettings(), "settings-picture", 560, 620)
        await shoot(KeyboardSettings(), "settings-keyboard", 560, 680)
        await shoot(ControllerSettings(), "settings-controllers", 560, 680)
        m.open(disc)
        await wait(3)
        m.switchOff()
        check("switches off", !m.isOn)
        let kept = FileManager.default.enumerator(at: AppSettings.folder("States"), includingPropertiesForKeys: nil)?.compactMap { ($0 as? URL)?.lastPathComponent } ?? []
        check("only states that were asked for are kept", !kept.contains { $0.hasPrefix("Resume") }, "\(kept)")
    }
}
