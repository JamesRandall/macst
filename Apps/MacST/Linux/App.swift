import STKit
import CGtk
import Foundation

/// MacST on Linux: a GNOME app (GTK 4 and libadwaita), one at a time, so
/// files opened again go to the one that's running. (The Mac's is UI/MacSTApp.swift.)
@MainActor
enum App {
    nonisolated static let name = "MacST", id = "com.accidentalfish.MacST", command = "macst"
    static let repository = "JamesRandall/macst"
    /// What the shortcuts have in place of the Mac's Command key: Control's one of the ST's own.
    static let key = "<Alt>"
    static let about = "Atari’s STs, from the 520ST to the Mega STE, free under the GPL.\n\nThe ROM that’s built in is EmuTOS, by the EmuTOS development team, which is under the GPL too. Atari’s own TOS isn’t included.\n\nThanks to everyone who worked out how the machine really behaves, and wrote it down."
    static let keywords = "Atari ST Emulator"

    static func main() -> Int32 {
        // The ST's clock keeps local time.
        setenv("ST_UTC_OFFSET", "\(TimeZone.current.secondsFromGMT())", 1)
        // (The tests' own ROMs aren't for the user's Trash.)
        if !AppSettings.isSelfTest { ROMLibrary.trash = { try Platform.trash($0) } }
        MainLoop.install()
        let app = Application(id: AppSettings.isSelfTest ? id + ".SelfTest" : id)
        app.onStartup {
            app.followSystemAppearance()
            Styles.install()
            Commands.install()
            _ = InputCenter.shared
            AppAgent.shared.start()
            Updates.start()
        }
        app.onActivate {
            if let w = app.windows.first { gtk_window_present(w) } else { first() }
        }
        app.onOpen { urls in
            guard let u = urls.first(where: Machine.canOpen) else { if app.windows.isEmpty { first() }; return }
            Machine.shared.open(u)
            Windows.close(.welcome)
        }
        app.onShutdown { Machine.shared.switchOff(); AppSettings.store.synchronize() }
        return app.run(CommandLine.arguments)
    }

    private static func first() {
        switch LaunchScreen.preference {
        case .welcome: Windows.open(.welcome)
        case .console: Windows.open(.console)
        case .library: Windows.open(.library)
        }
        if WhatsNew.shouldShowOnLaunch() { MainLoop.after(0.5) { Windows.open(.whatsNew) } }
        if AppSettings.isSelfTest, ProcessInfo.processInfo.environment["MACST_AGENT_SOCKET"] == nil { SelfTest.start() }
    }
}

/// The app's windows, opened from anywhere: one of each.
extension Windows {
    private static var there: [ID: Window] = [:]
    static func existing(_ id: ID) -> Window? { there[id] }

    static func open(_ id: ID) {
        if let w = there[id] { return w.present() }
        let w = make(id)
        there[id] = w
        Commands.shortcuts(w, id)
        w.onCloseRequest {
            // With the welcome screen as the opening screen, it's a place to come back to: closing the last other window brings it back.
            if id != .welcome, there.count == 1, LaunchScreen.preference == .welcome, !AppSettings.isSelfTest { open(.welcome) }
            return false
        }
        w.onDestroy { there[id] = nil }
        w.onActiveChanged { _ in
            // (Going from one of its windows to another isn't leaving it.)
            MainLoop.after(0.2) { Machine.shared.background(!there.values.contains { $0.isActive }) }
        }
        w.present()
    }
    static func close(_ id: ID) { there[id]?.close() }

    private static func make(_ id: ID) -> Window {
        switch id {
        case .welcome: WelcomeWindow.make()
        case .console: ConsoleWindow.make()
        case .library: LibraryWindow.make()
        case .disc: DiscWindow.make()
        case .configure: ConfigureWindow.make()
        case .machines: MyMachinesWindow.make()
        case .roms: ROMsWindow.make()
        case .printer: PrintCentreWindow.make()
        case .debugger: DebuggerWindow.make()
        case .graphics: GraphicsWindow.make()
        case .chips: ChipsWindow.make()
        case .agentSetup: AgentWindows.setup()
        case .agentLog: AgentWindows.log()
        case .whatsNew: WhatsNewWindow.make()
        }
    }
}

/// Everything the menus and shortcuts do.
@MainActor
struct Command {
    let id: String, title: () -> String, keys: [String], on: () -> Bool, ticked: (() -> Bool)?, run: () -> Void
    init(_ id: String, _ title: @autoclosure @escaping () -> String, _ keys: String..., when on: @autoclosure @escaping () -> Bool = true, ticked: (() -> Bool)? = nil, _ run: @escaping () -> Void) {
        (self.id, self.title, self.keys, self.on, self.ticked, self.run) = (id, title, keys, on, ticked, run)
    }
    /// For a menu.
    var item: MenuEntry { MenuItem(title(), "app." + id, accel: keys.first) }
}

@MainActor
enum Commands {
    private static var m: Machine { .shared }
    private static var s: AppSettings { .shared }
    private static func cmd(_ k: String) -> String { App.key + k }

    /// (Where the Mac has ⌥⌘ it's Alt and Ctrl, but for those the desktop has uses for.)
    static let all: [Command] = [
        Command("open", "Open…", cmd("o")) { m.openFile() },
        Command("clear-recent", "Clear Menu", when: !s.recent.isEmpty) { s.recent = [] },
        Command("library", "Game Library", cmd("l")) { Windows.open(.library) },
        Command("new-disc", "New Disc…", cmd("<Shift>n"), when: m.isOn) { m.newDisc(0) },
        Command("quick-save", "Quick Save", cmd("s"), when: m.isOn) { m.quickSave() },
        Command("quick-load", "Quick Load", cmd("<Control>s"), when: m.isOn) { m.quickLoad() },
        Command("save-state", "Save State As…", when: m.isOn) { m.saveStateAs() },
        Command("load-state", "Load State…", when: m.isOn) { m.loadStateFrom() },
        Command("screenshot", "Save Screenshot", cmd("<Shift>s"), when: m.isOn) { m.screenshot() },
        Command("copy-screenshot", "Copy Screenshot", cmd("<Shift>c"), when: m.isOn) { m.copyScreenshot() },
        Command("record", m.recording == nil ? "Record Movie" : "Stop Recording", cmd("<Shift>r"), when: m.isOn) { m.toggleRecording() },
        Command("copy", "Copy the Words on the Screen", cmd("c"), when: m.isOn) { m.copyText() },
        Command("paste", "Paste, by Typing", cmd("v"), when: m.isOn) { m.paste() },
        Command("stop-typing", "Stop Typing", when: m.isOn) { m.stopTyping() },
        Command("size-1", "Small", cmd("1"), when: m.isOn) { ConsoleWindow.size(1.5) },
        Command("size-2", "Double Size", cmd("2"), when: m.isOn) { ConsoleWindow.size(2) },
        Command("size-3", "Triple Size", cmd("3"), when: m.isOn) { ConsoleWindow.size(3) },
        Command("full-screen", "Full Screen", "F11") { ConsoleWindow.toggleFullScreen() },
        Command("pause", m.paused ? "Resume" : "Pause", cmd("p"), when: m.isOn) { m.togglePause() },
        Command("speed", "Full Speed", cmd("<Shift>f"), when: m.isOn, ticked: { m.fullSpeed }) { m.toggleSpeed() },
        Command("back-1", "Back 1 Second", when: m.isOn && s.rewindEnabled) { m.rewind(1) },
        Command("back-5", "Back 5 Seconds", cmd("bracketleft"), when: m.isOn && s.rewindEnabled) { m.rewind(5) },
        Command("back-30", "Back 30 Seconds", when: m.isOn && s.rewindEnabled) { m.rewind(30) },
        Command("timeline", "Rewind…", cmd("<Control>bracketleft"), when: m.isOn && s.rewindEnabled) { Windows.open(.console); m.showingTimeline = true },
        Command("press-help", "Help", when: m.isOn) { press("HELP") },
        Command("press-undo", "Undo", when: m.isOn) { press("UNDO") },
        Command("press-insert", "Insert", when: m.isOn) { press("INSERT") },
        Command("press-home", "Clr Home", when: m.isOn) { press("HOME") },
        Command("press-print", "Alternate and Help: Print the Screen", when: m.isOn) { press("ALT", "HELP") },
        Command("press-both", "Both Mouse Buttons", when: m.isOn) {
            InputCenter.shared.mouse([.leftButton, .rightButton], down: true)
            MainLoop.after(1) { InputCenter.shared.mouse([.leftButton, .rightButton], down: false) }
        },
        Command("capture", m.mouseCaptured ? "Release the Mouse" : "Capture the Mouse", cmd("<Control>m"), when: m.isOn) { Windows.open(.console); ConsoleWindow.capture(!m.mouseCaptured) },
        Command("joystick", "Joystick on the Keyboard", cmd("j"), ticked: { s.keyboardJoystick }) { m.setKeyboardJoystick(!s.keyboardJoystick) },
        Command("reset", "Reset", cmd("r"), when: m.isOn) { m.reset() },
        Command("power", "Power Cycle", cmd("<Control>r"), when: m.isOn) { m.powerCycle() },
        Command("configure", "Configure Machine…", cmd("k")) { Windows.open(.configure) },
        Command("save-machine", "Save to My Machines…") { MyMachines.shared.ask(m.setup) },
        Command("machines", "My Machines", cmd("<Shift>k")) { Windows.open(.machines) },
        Command("discs", "Discs", cmd("i")) { Windows.open(.disc) },
        Command("printer", "Print Centre", cmd("<Control>p")) { Windows.open(.printer) },
        Command("roms", "ROMs…", cmd("<Shift>o")) { Windows.open(.roms) },
        Command("hurry", "Hurry While Loading", ticked: { s.hurryLoading }) { s.hurryLoading.toggle(); m.optionsChanged() },
        Command("drive-noises", "Drive Noises", ticked: { s.driveNoises }) { s.driveNoises.toggle(); m.optionsChanged() },
        Command("mute", "Mute", cmd("<Shift>m"), ticked: { s.muted }) { s.muted.toggle(); m.applyVolume() },
        Command("debugger", "Debugger", cmd("d"), when: m.isOn) { Windows.open(.debugger) },
        Command("chips", "Chips & System", cmd("b"), when: m.isOn) { Windows.open(.chips) },
        Command("graphics", "Graphics", cmd("<Shift>d"), when: m.isOn) { Windows.open(.graphics) },
        Command("step-over", "Step Over", "F6", when: m.isOn) { m.debugger.step("over") },
        Command("step-into", "Step Into", "F7", when: m.isOn) { m.debugger.f7(back: false) },
        Command("step-out", "Step Out", "F8", when: m.isOn) { m.debugger.step("out") },
        Command("step-frame", "Next Frame", "F9", when: m.isOn) { m.debugger.step("frame") },
        Command("step-line-over", "Next Source Line", when: m.isOn) { m.debugger.step("line_over") },
        Command("step-line", "Into Source Line", when: m.isOn) { m.debugger.step("line") },
        Command("step-scanline", "Next Scanline", when: m.isOn) { m.debugger.step("scanline") },
        Command("step-interrupt", "Next Interrupt", when: m.isOn) { m.debugger.step("interrupt") },
        Command("step-back", "Step Back", "<Shift>F7", when: m.isOn) { m.debugger.f7(back: true) },
        Command("run-back", "Run Backwards to Breakpoint", "<Shift>F5", when: m.isOn) { m.debugger.shiftF5() },
        Command("load-symbols", "Load Symbols…", when: m.isOn) { m.debugger.loadSymbols() },
        Command("forget-symbols", "Forget Symbols", when: m.isOn && m.debugger.symbolCount > 0) { m.debugger.run("clear_symbols") },
        Command("connect-agent", "Connect an AI Agent…") { Windows.open(.agentSetup) },
        Command("agent-log", "Activity Log") { Windows.open(.agentLog) },
        Command("welcome", "Welcome to \(App.name)") { Windows.open(.welcome) },
        Command("preferences", "Preferences", cmd("comma")) { SettingsWindow.show() },
        Command("shortcuts", "Keyboard Shortcuts", cmd("question")) { ShortcutsWindow.show() },
        Command("whats-new", "What’s New in \(App.name)") { Windows.open(.whatsNew) },
        Command("check-updates", "Check for Updates…") { Updates.check() },
        Command("about", "About \(App.name)") { AboutWindow.show() },
        Command("quit", "Quit", cmd("q")) { Application.shared.quit() },
    ] + (1...9).map { n in Command("disc-\(n)", "Disc \(n) of the Set, in A:", cmd("<Control>\(n)"), when: discs(0).count >= n) { discs(0)[n - 1].put() } }
    /// Their keys only work in the debugger's window: the ST has function keys of its own.
    private static let stepping: Set = ["step-over", "step-into", "step-out", "step-frame", "step-back", "run-back"]
    private static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    static func item(_ id: String) -> MenuEntry { stepping.contains(id) ? MenuItem(byID[id]!.title(), "app." + id) : byID[id]!.item }
    static func items(_ ids: String...) -> [MenuEntry] { ids.map(item) }
    static func isOn(_ id: String) -> Bool { byID[id]!.on() }

    private static func press(_ k: String...) { InputCenter.shared.tap(Set(k.compactMap(Keys.code)), seconds: 0.2) }

    /// The discs that came with what's running, to swap between.
    private struct Swap { let name: String, isIn: Bool, put: @MainActor () -> Void }
    private static func discs(_ drive: Int) -> [Swap] {
        let now = m.floppies.indices.contains(drive) ? m.floppies[drive]?.name : nil, files = m.otherDiscs
        if m.discSet.count > 1 { return m.discSet.prefix(20).enumerated().map { i, n in Swap(name: n, isIn: n == now) { m.swap(i, drive: drive) } } }
        guard files.count > 1 else { return [] }
        return files.prefix(20).map { u in let n = u.deletingPathExtension().lastPathComponent; return Swap(name: n, isIn: n == now) { m.insert(u, drive: drive) } }
    }

    static func install() {
        let map = OpaquePointer(Application.shared.app), object = Application.shared.object
        for c in all {
            let a = c.ticked.map { t in Action(toggle: c.id, isOn: t()) { _ in c.run() } } ?? Action(c.id) { c.run() }
            g_action_map_add_action(map, a.gAction)
            object.track { a.isEnabled = c.on(); if let t = c.ticked { a.isOn = t() } }
        }
        func choice(_ name: String, _ value: @escaping () -> String, _ set: @escaping (String) -> Void) {
            let a = Action(choice: name, value: value()) { if $0 != value() { set($0) } }
            g_action_map_add_action(map, a.gAction)
            object.track { a.value = value() }
        }
        choice("display", { s.displayStyle.rawValue }) { s.displayStyle = DisplayStyle(rawValue: $0) ?? .crt }
        choice("picture", { s.pictureSize.rawValue }) { s.pictureSize = PictureSize(rawValue: $0) ?? .monitor }
        // (One of the user's own, or else a model.)
        choice("model", { MyMachines.shared.entries.first { $0.setup == m.setup }.map { "mine " + $0.id } ?? m.setup.model }) { v in
            if v.hasPrefix("mine ") { if let e = MyMachines.shared.entries.first(where: { "mine " + $0.id == v }) { m.change(to: e.setup) } } else { m.change(to: s.setup(for: v)) }
        }
        func about(_ name: String, whenOn: Bool = true, _ run: @escaping @MainActor (String) -> Void) {
            let a = Action(about: name, run)
            g_action_map_add_action(map, a.gAction)
            if whenOn { object.track { a.isEnabled = m.isOn } }
        }
        about("open-path", whenOn: false) { m.open(URL(fileURLWithPath: $0)) }
        about("save-slot") { m.quickSave(Int($0) ?? 1) }
        about("load-slot") { m.quickLoad(Int($0) ?? 1) }
        about("insert") { m.insertDisc(Int($0) ?? 0) }
        about("new-disc-in") { m.newDisc(Int($0) ?? 0) }
        about("eject") { m.eject(Int($0) ?? 0) }
        about("reveal-disc") { if let d = Int($0), m.floppies.indices.contains(d), let u = m.floppies[d]?.file { Platform.reveal(u) } }
        for d in 0..<2 {
            choice("disc-in-\(d)", { discs(d).firstIndex { $0.isIn }.map(String.init) ?? "" }) { n in if let n = Int(n), discs(d).indices.contains(n) { discs(d)[n].put() } }
            let on = { m.floppies.indices.contains(d) && m.floppies[d]?.protected == true }
            let a = Action(toggle: "protect-\(d)", isOn: on()) { m.protect(d, $0) }
            g_action_map_add_action(map, a.gAction)
            object.track { a.isOn = on() }
        }
    }

    /// They're each window's own, heard as a key comes back up from what has the keyboard: so that a text field keeps its own, and so does the ST.
    static func shortcuts(_ w: Window, _ id: Windows.ID) { w.shortcuts(those(id)) }
    static func keys(in id: Windows.ID) -> [String] { those(id).flatMap(\.accels) }
    private static func those(_ id: Windows.ID) -> [(action: String, accels: [String])] {
        all.filter { !$0.keys.isEmpty && (id == .debugger || !stepping.contains($0.id)) }.map { c in
            // (Elsewhere, what every other app has does as well.)
            ("app." + c.id, c.keys + (id == .console ? [] : ["quit": ["<Control>q"], "preferences": ["<Control>comma"], "shortcuts": ["<Control>question"]][c.id] ?? []))
        } + [("window.close", id == .console ? ["<Alt>w"] : ["<Alt>w", "<Control>w"])]
    }

    // MARK: Menus

    static var recent: [MenuEntry] { s.recent.prefix(10).map { MenuItem(GameLibrary.tidy((($0 as NSString).lastPathComponent as NSString).deletingPathExtension), "app.open-path", target: $0) } }
    static var states: [MenuEntry] {
        // (Looked for again when one's saved, which says so.)
        _ = m.notice
        return [MenuSection { for i in 1..<5 { MenuItem("Save to Slot \(i)", "app.save-slot", target: "\(i)") } },
                MenuSection { for i in 1..<5 { MenuItem("Load Slot \(i)", FileManager.default.fileExists(atPath: m.quickURL(i).path) ? "app.load-slot" : "app.nothing-there", target: "\(i)") } },
                MenuSection { items("save-state", "load-state") }]
    }
    private static func swaps(_ d: Int) -> [MenuEntry] { discs(d).enumerated().map { i, x in MenuItem(x.name, "app.disc-in-\(d)", target: "\(i)", accel: d == 0 && i < 9 ? cmd("<Control>\(i + 1)") : nil) } }
    static var media: [MenuEntry] {
        [MenuSection { item("open") },
         MenuSection {
             for (d, f) in m.floppies.enumerated() {
                 Submenu("\(Machine.drive(d)) \(f?.name ?? "Empty")") {
                     MenuSection { swaps(d) }
                     MenuSection { MenuItem("Put In a Disc…", "app.insert", target: "\(d)"); MenuItem("New Disc…", "app.new-disc-in", target: "\(d)") }
                     if let f {
                         MenuSection {
                             MenuItem("Write-protected", "app.protect-\(d)")
                             MenuItem("What’s On It", "app.discs")
                             if f.file != nil { MenuItem("Show in Files", "app.reveal-disc", target: "\(d)") }
                             MenuItem("Eject", "app.eject", target: "\(d)")
                         }
                     }
                 }
             }
         },
         MenuSection("Recent") { recent; if !recent.isEmpty { item("clear-recent") } }]
    }
    /// The models, each as it was last fitted out; and the user's own.
    static var models: [MenuEntry] {
        [MenuSection { for x in STModel.all { MenuItem(x.title, "app.model", target: x.name) } },
         MenuSection { for e in MyMachines.shared.entries { MenuItem(e.name, "app.model", target: "mine " + e.id) } },
         MenuSection { items("configure", "save-machine", "machines", "roms") }]
    }
    static var display: [MenuEntry] {
        [MenuSection { for d in DisplayStyle.allCases { MenuItem(d.name, "app.display", target: d.rawValue) } },
         MenuSection { for d in PictureSize.allCases { MenuItem(d.name, "app.picture", target: d.rawValue) } },
         MenuSection { items("size-1", "size-2", "size-3", "full-screen") }]
    }
    /// The one behind the button with three lines.
    static var main: [MenuEntry] {
        [MenuSection {
             Submenu("Discs and Programs") { media; MenuSection { items("library", "new-disc", "discs") } }
             Submenu("States and Pictures") { MenuSection { items("quick-save", "quick-load") }; Submenu("States") { states }; MenuSection { items("screenshot", "copy-screenshot", "record") }; MenuSection { items("copy", "paste", "stop-typing") } }
             Submenu("View") { display }
             Submenu("Machine") {
                 MenuSection { items("pause", "speed", "mute") }
                 MenuSection { items("back-5", "timeline") }
                 MenuSection { Submenu("Press") { items("press-help", "press-undo", "press-insert", "press-home", "press-print", "press-both") }; items("capture", "joystick") }
                 MenuSection { items("reset", "power") }
                 MenuSection { Submenu("Model") { models }; items("configure", "machines", "printer") }
                 MenuSection { items("hurry", "drive-noises") }
             }
             Submenu("Debug") {
                 MenuSection { items("debugger", "chips", "graphics") }
                 MenuSection { items("step-over", "step-into", "step-out", "step-frame", "step-back", "run-back") }
                 MenuSection { items("load-symbols") }
             }
             Submenu("AI Agents") { items("connect-agent", "agent-log") }
         },
         MenuSection { items("welcome", "preferences", "roms", "shortcuts") },
         MenuSection { items("whats-new", "check-updates", "about", "quit") }]
    }
    /// A menu that keeps up with what it says.
    static func live(_ w: Widget, _ entries: @escaping () -> [MenuEntry], _ put: @escaping (Menu) -> Void) {
        var old = ""
        w.track {
            let new = entries(), now = String(describing: new)
            if now != old { old = now; put(Menu(entries: new)) }
        }
    }
}

enum Styles {
    @MainActor static func install() {
        let css = """
        .screen { background: black; }
        .badge { background: alpha(black, 0.72); color: white; border-radius: 99px; padding: 8px 14px; font-weight: 600; }
        .count { background: alpha(currentColor, 0.12); border-radius: 99px; padding: 0 7px; }
        .new { background: @accent_bg_color; color: @accent_fg_color; border-radius: 99px; padding: 2px 8px; font-weight: 700; font-size: 80%; }
        .light-label { font-size: 6.5pt; font-weight: 600; opacity: 0.6; }
        .changed { color: @error_color; }
        .off { text-decoration: line-through; color: @error_color; }
        .mono { font-family: monospace; font-size: 95%; }
        .warns { color: @warning_color; }
        .fitted { background: alpha(@success_color, 0.2); color: @success_color; border-radius: 99px; padding: 1px 7px; font-size: 75%; font-weight: 600; }
        .tag { background: alpha(currentColor, 0.12); border-radius: 99px; padding: 1px 7px; font-size: 75%; font-weight: 500; }
        .tag.ste { background: alpha(#9141ac, 0.25); color: mix(#9141ac, @window_fg_color, 0.45); }
        button.choice { padding: 12px; border-radius: 12px; border: 2px solid transparent; background: alpha(currentColor, 0.06); font-weight: normal; } button.choice:hover { background: alpha(currentColor, 0.1); }
        button.choice.chosen { border-color: @accent_color; background: alpha(@accent_bg_color, 0.12); }
        .drop-here { border: 2px dashed alpha(currentColor, 0.35); border-radius: 18px; padding: 20px; background: alpha(currentColor, 0.04); }
        .bar { border-top: 1px solid alpha(currentColor, 0.12); padding: 12px 20px; }
        .desk { background: alpha(currentColor, 0.08); }
        .sheet { box-shadow: 0 2px 7px alpha(black, 0.35); }
        .over { outline: 4px solid @accent_color; outline-offset: -8px; border-radius: 12px; }
        window.home { color: white; background-color: \(Look.night.css(1)); background-image: radial-gradient(circle at 5% 0%, \(Look.red.css(0.26)), transparent 48%), radial-gradient(circle at 100% 15%, \(Look.green.css(0.13)), transparent 52%), radial-gradient(circle at 50% 110%, \(Look.blue.css(0.10)), transparent 56%); }
        window.home headerbar { background: transparent; color: white; }
        .hero { font-size: 48pt; font-weight: 800; }
        .home-card { background: alpha(white, 0.055); border-radius: 18px; padding: 16px; border: 1.5px solid alpha(white, 0.08); }
        .home-card:hover { background: alpha(white, 0.085); }
        .home-card.first { border-color: \(Look.red.css(0.5)); } .home-card.second { border-color: \(Look.green.css(0.5)); } .home-card.third { border-color: \(Look.blue.css(0.5)); }
        button.first { background: \(Look.red.css(1)); color: white; } button.second { background: \(Look.green.css(1)); color: black; } button.third { background: \(Look.blue.css(1)); color: white; }
        button.explore { background: alpha(white, 0.05); border-radius: 12px; padding: 12px; } button.explore:hover { background: alpha(white, 0.1); }
        button.tile { padding: 6px; border-radius: 14px; }
        """
        let provider = gtk_css_provider_new()!
        gtk_css_provider_load_from_string(provider, css)
        gtk_style_context_add_provider_for_display(gdk_display_get_default(), OpaquePointer(provider), guint(GTK_STYLE_PROVIDER_PRIORITY_APPLICATION))
        if let u = Files.shared("icons", source: "Resources/Linux/icons") { gtk_icon_theme_add_search_path(gtk_icon_theme_get_for_display(gdk_display_get_default()), u.path) }
    }
}

/// A colour, for CSS and for Cairo.
struct Paint {
    let r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { (self.r, self.g, self.b) = (r, g, b) }
    init(_ rgb: Int) { self.init(Double(rgb >> 16 & 255) / 255, Double(rgb >> 8 & 255) / 255, Double(rgb & 255) / 255) }
    init(hue: Double, saturation s: Double, brightness v: Double) {
        let f = { (n: Double) -> Double in let k = (n + hue * 6).truncatingRemainder(dividingBy: 6); return v - v * s * max(0, min(k, 4 - k, 1)) }
        self.init(f(5), f(3), f(1))
    }
    func css(_ a: Double) -> String { "rgba(\(Int(r * 255)), \(Int(g * 255)), \(Int(b * 255)), \(a))" }
}

/// MacST's own colours: those of the stripe, with night behind them.
enum Look {
    static let red = Paint(0.93, 0.26, 0.27), orange = Paint(0.96, 0.55, 0.17), yellow = Paint(0.97, 0.80, 0.22), green = Paint(0.30, 0.76, 0.40), blue = Paint(0.22, 0.52, 0.95), purple = Paint(0.62, 0.36, 0.86), night = Paint(0.05, 0.055, 0.08)
    static let stripe = [red, orange, yellow, green, blue, purple]
}

/// What comes with the app: installed in its share folder, or in the source tree.
enum Files {
    static let root: URL? = {
        // (Apps/MacST/Linux/App.swift.)
        let u = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { u, _ in u.deletingLastPathComponent() }
        return FileManager.default.fileExists(atPath: u.appendingPathComponent("Package.swift").path) ? u : nil
    }()
    static let executable = URL(fileURLWithPath: "/proc/self/exe").resolvingSymlinksInPath()
    /// Beside the executable, as scripts/install-linux.sh has it.
    static let installed: URL? = {
        let u = executable.deletingLastPathComponent().appendingPathComponent("share")
        return FileManager.default.fileExists(atPath: u.appendingPathComponent("version").path) ? u : nil
    }()
    static func shared(_ name: String, source: String) -> URL? {
        [installed?.appendingPathComponent(name), installed == nil ? root?.appendingPathComponent(source) : nil].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0.path) }
    }
    static var version: String? {
        installed.flatMap { try? String(contentsOf: $0.appendingPathComponent("version"), encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
