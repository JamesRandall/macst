import STKit
import CGtk
import Foundation

/// The ST's window: the monitor, and what's along the top.
@MainActor
enum ConsoleWindow {
    private(set) static weak var area: GLArea?
    private static var m: Machine { .shared }

    static func make() -> Window {
        let w = Window(title: App.name, width: 960, height: 762), screen = screen()
        area = screen
        let badge = Button { m.stopReason == nil ? m.resume() : Windows.open(.debugger) }.style("badge", "flat").align(horizontal: GTK_ALIGN_START, vertical: GTK_ALIGN_START).margin(14)
        let hurry = Label("", style: "badge", "numeric").align(horizontal: GTK_ALIGN_START, vertical: GTK_ALIGN_START).margin(14).canTarget(false)
        let notice = Label("", style: "badge").align(horizontal: GTK_ALIGN_CENTER, vertical: GTK_ALIGN_END).margin(bottom: 24).canTarget(false)
        let over = Overlay(screen) { badge; hurry; notice }
        over.style("screen")
        over.track {
            let stopped = m.paused || m.stopReason != nil
            badge.isVisible = m.isOn && stopped
            badge.label = m.stopReason ?? "Paused"
            hurry.isVisible = m.isOn && !stopped && m.hurrying
            if m.hurrying { hurry.text = m.lights.contains(.typing) ? "Typing" : "\(m.lights.contains(.starting) ? "Starting" : "Loading"), \(Int(max(1, m.speed)))× speed" }
            notice.isVisible = m.notice != nil
            if let n = m.notice { notice.text = n }
        }
        over.onDropFiles { u, _, _ in
            guard let f = u.first(where: Machine.canOpen) else { return false }
            m.open(f)
            return true
        }

        let title = WindowTitle(App.name), (bar, extras) = toolbar(title), view = ToolbarView(content: over).top(bar)
        w.content = view
        w.minimumSize(width: 480, height: 390)
        // Those that are in the menu as well make way when it's narrow.
        let narrow = adw_breakpoint_new(adw_breakpoint_condition_parse("max-width: 820px"))
        for b in extras {
            var v = GValue()
            g_value_init(&v, linux_type_boolean())
            g_value_set_boolean(&v, 0)
            adw_breakpoint_add_setter(narrow, b.object.gObject, "visible", &v)
        }
        adw_application_window_add_breakpoint(cast(w.widget), narrow)

        w.track { w.title = m.title; title.title = m.title; title.subtitle = subtitle }
        w.object.onChange("fullscreened") { view.revealsTopBars = !w.isFullscreen }
        // The keyboard's the ST's: a button that's been clicked, or a menu that's closed, gives it back.
        w.object.onChange("focus-widget") {
            guard m.isOn, let f = gtk_window_get_focus(w.window), gtk_widget_is_ancestor(f, bar.widget) != 0, gtk_widget_get_native(f) == gtk_widget_get_native(bar.widget) else { return }
            MainLoop.after(0) { screen.grabFocus() }
        }
        // (Said once, and then forgotten.)
        w.track { if let e = m.error { MainLoop.after(0) { m.error = nil; Ask.tell(App.name, e) } } }
        w.track { if m.showingTimeline { MainLoop.after(0) { RewindDialog.show(over: w) } } }
        w.track { _ = m.timesOn; MainLoop.after(0) { if m.isOn { screen.grabFocus() } } }
        // Opening it switches it on, as closing it switches it off. (Not at once: whoever opened it may have something to put in first.)
        MainLoop.after(0) { if Windows.existing(.console) != nil { m.switchOn() } }
        w.onDestroy { capture(false); m.switchOff(); m.renderer = nil }
        return w
    }

    private static var subtitle: String {
        var s = m.program == nil ? [] : [m.setup.info.title]
        s.append(m.setup.summary)
        if m.mouseCaptured { s.append("Alt+Ctrl+M releases the mouse") } else if AppSettings.shared.keyboardJoystick { s.append("Joystick on the keyboard") }
        if m.fullSpeed { s.append("\(m.speed.formatted(.number.precision(.fractionLength(1))))× speed") }
        return s.joined(separator: " · ")
    }

    // MARK: Along the top

    private static func toolbar(_ title: WindowTitle) -> (HeaderBar, [Widget]) {
        let bar = HeaderBar(title: title)
        func button(_ icon: String, _ help: String, _ id: String) -> Button { Button(icon: icon).action("app." + id).tooltip(help) }
        func split(_ icon: String, _ help: String, _ id: String, _ entries: @escaping () -> [MenuEntry]) -> SplitButton {
            let b = SplitButton(icon: icon, menu: Menu(entries: [])) { Commands.all.first { $0.id == id }?.run() }
            Commands.live(b, entries) { b.setMenu($0) }
            return b.tooltip(help)
        }
        let pause = button("media-playback-pause-symbolic", "Pause", "pause")
        pause.track { pause.iconName = m.paused ? "media-playback-start-symbolic" : "media-playback-pause-symbolic"; pause.tooltip(m.paused ? "Resume" : "Pause") }
        let speed = ToggleButton(icon: "media-seek-forward-symbolic").action("app.speed").tooltip("Run as fast as possible")
        let joystick = ToggleButton(icon: "input-gaming-symbolic").action("app.joystick").tooltip("Make the arrow keys and the space bar the joystick")
        let model = split("computer-symbolic", "Configure the machine", "configure") { Commands.models }
        let state = split("document-save-symbolic", "Save where you are", "quick-save") { Commands.states }
        let rewind = split("media-seek-backward-symbolic", "Go back 5 seconds", "back-5") { [MenuSection { Commands.items("back-1", "back-5", "back-30") }, MenuSection { Commands.item("timeline") }] }
        rewind.track { rewind.isEnabled = Commands.isOn("back-5") }
        state.track { state.isEnabled = m.isOn }
        let library = button("view-grid-symbolic", "The Game Library", "library"), shot = button("camera-photo-symbolic", "Save a screenshot", "screenshot")
        for b in [library, split("document-open-symbolic", "Open a disc or program", "open") { Commands.media }, model,
                  button("view-refresh-symbolic", "The button on the back: start again", "reset"), rewind, pause, speed, joystick] as [Widget] { bar.start(b) }
        let menu = MenuButton(icon: "open-menu-symbolic").primary().tooltip("Menu")
        Commands.live(menu, { Commands.main }) { menu.menu = $0 }
        bar.end(menu)
        let green = Paint(0.2, 0.82, 0.35), orange = Paint(1, 0.6, 0.1)
        bar.end(Box(.horizontal, spacing: 4) {
            agentLight()
            bulb("POWER", { m.lights.contains(.halted) ? orange : green }) { m.isOn }.margin(horizontal: 5).tooltip("On, whatever it’s doing. (Orange if the processor’s given up.)")
            for d in 0..<2 {
                let b = Button(child: bulb(d == 0 ? "A" : "B", { m.lights.contains(.writing) ? orange : green }) { m.lights.contains(.drive(d)) }) { Windows.open(.disc) }.style("flat", "light")
                b.track { b.isVisible = m.floppies.count > d; b.tooltip((m.floppies.indices.contains(d) ? m.floppies[d]?.name : nil) ?? "\(Machine.drive(d)) is empty") }
            }
            let hard = Button(child: bulb("HD", { green }) { m.lights.contains(.hardDisc) }) { Windows.open(.disc) }.style("flat", "light").tooltip("The hard discs")
            hard.track { hard.isVisible = !m.setup.hardDiscs.isEmpty }
        }.margin(horizontal: 4))
        for b in [state, shot] as [Widget] { bar.end(b) }
        return (bar, [library, model, speed, joystick, state, shot])
    }
    private static func bulb(_ name: String, _ colour: @escaping () -> Paint, _ on: @escaping () -> Bool) -> Box {
        weak var me: DrawingArea?
        let d = DrawingArea(width: 11, height: 11) { c, w, h in
            let lit = on()
            if lit { c.paint(colour(), 0.3); c.circle(Double(w) / 2, Double(h) / 2, radius: 5.5); c.fill(); c.paint(colour()) } else if let me { c.foreground(of: me, alpha: 0.25) }
            c.circle(Double(w) / 2, Double(h) / 2, radius: 3.5)
            c.fill()
        }
        me = d
        d.align(horizontal: GTK_ALIGN_CENTER)
        let b = Box(.vertical, spacing: 1) { d; Label(name, style: "light-label") }.align(vertical: GTK_ALIGN_CENTER)
        b.track { _ = colour(); b.accessibleLabel("\(name) light \(on() ? "on" : "off")"); d.queueDraw() }
        return b
    }
    /// An agent's attached; and it's lit while it's doing something.
    private static func agentLight() -> Widget {
        let log = AgentLog.shared, b = Button(child: bulb("MCP", { Paint(0.2, 0.82, 0.35) }) { AgentLog.shared.callsRunning > 0 }) { Windows.open(.agentLog) }.style("flat", "light")
        b.track {
            b.isVisible = log.connections > 0
            b.tooltip(log.connections == 1 ? "An AI agent is attached: click for the activity log" : "\(log.connections) AI agents are attached: click for the activity log")
        }
        return b
    }

    /// The window at so many times a monitor's 384 by 286.
    static func size(_ n: Double) {
        guard let w = Windows.existing(.console), let area, !w.isFullscreen else { return }
        w.setDefaultSize(width: Int32(384 * n), height: Int32(286 * n) + w.height - area.height)
    }
    static func toggleFullScreen() { if let w = Windows.existing(.console) { w.isFullscreen.toggle() } }

    // MARK: The mouse

    /// Where the pointer was last, while the mouse is the ST's.
    private static var last: (x: Double, y: Double)?
    private static var hidden = false { didSet { if hidden != oldValue { area?.cursor(hidden ? "none" : nil) } } }
    private static var follows: Bool { AppSettings.shared.mouseMode == .follow }
    private static var wantsMouse: Bool { AppSettings.shared.port1 == .mouse && m.isOn }

    /// The mouse is the ST's, until it's released. (GTK can't hold the pointer still with Wayland, so it's hidden, and followed while it's over the picture.)
    static func capture(_ on: Bool) {
        guard on != m.mouseCaptured, let area else { return }
        guard on else { m.mouseCaptured = false; last = nil; hidden = false; return }
        // (After a menu's given the keyboard back.)
        MainLoop.after(area.hasFocus ? 0 : 0.15) {
            area.grabFocus()
            m.mouseCaptured = true
            hidden = true
            m.say("The mouse is the ST’s: Alt+Ctrl+M gets it back")
        }
    }
    private static func moved(_ x: Double, _ y: Double) {
        guard wantsMouse, Windows.existing(.console)?.isActive == true else { hidden = false; return }
        if m.mouseCaptured {
            if let last { InputCenter.shared.mouseMoved(dx: x - last.x, dy: y - last.y) }
            last = (x, y)
            return
        }
        guard follows, let p = spot(x, y) else { hidden = false; return }
        hidden = p.inside
        InputCenter.shared.point(x: p.x, y: p.y)
    }
    /// Where that is in the ST's frame, or the nearest place to it.
    private static func spot(_ x: Double, _ y: Double) -> (x: Double, y: Double, inside: Bool)? {
        guard let r = m.renderer, let area else { return nil }
        let f = r.place(in: CGSize(width: Double(area.width), height: Double(area.height)))
        guard f.width > 1 else { return nil }
        let u = (x - Double(f.minX)) / Double(f.width), v = (y - Double(f.minY)) / Double(f.height), a = r.area
        return (a.x + min(1, max(0, u)) * a.width, a.y + min(1, max(0, v)) * a.height, (0...1).contains(u) && (0...1).contains(v))
    }

    private static func mouse(_ a: GLArea) {
        let motion = MotionController()
        motion.onMotion { x, y in moved(x, y) }
        motion.onLeave { last = nil; if !m.mouseCaptured { hidden = false } }
        a.add(motion)
        // One for each button, as they can be down together.
        for (n, b) in [(1, .leftButton), (2, .rightButton), (3, .rightButton)] as [(UInt32, Stick)] {
            let click = ClickGesture(button: n), down = Down()
            click.onPressed { [weak click] _, x, y in
                a.grabFocus()
                guard wantsMouse else { return }
                if !follows, !m.mouseCaptured { capture(true); last = (x, y); return }
                moved(x, y)
                // (Control and a click is the right button, for those without one.)
                let which = n == 1 && (click?.modifiers.rawValue ?? 0) & GDK_CONTROL_MASK.rawValue != 0 ? .rightButton : b
                down.button = which
                InputCenter.shared.mouse(which, down: true)
            }
            click.onReleased { _, _, _ in if let b = down.button { down.button = nil; InputCenter.shared.mouse(b, down: false) } }
            a.add(click)
        }
    }
    private final class Down { var button: Stick? }

    // MARK: The screen

    private static func screen() -> GLArea {
        let a = GLArea(), r = Renderer()
        m.renderer = r
        a.focusable(true).expand().accessibleLabel("The ST’s screen")
        a.onRealize {
            a.makeCurrent()
            if let e = a.errorMessage { return NSLog("\(App.name): there’s no OpenGL: \(e)") }
            r.setUp()
        }
        a.onUnrealize { a.makeCurrent(); r.tearDown() }
        a.onRender { r.draw(width: Int(a.width * a.scale), height: Int(a.height * a.scale)); return true }
        a.onTick { _ in if r.isBehind { a.queueRender() }; return true }
        a.track {
            let s = AppSettings.shared
            _ = (s.displayStyle, s.pictureSize)
            a.queueRender()
        }

        let keys = KeyController(), held = Held(), input = InputCenter.shared
        let down = { (value: UInt32, code: UInt32, state: GdkModifierType) -> Bool in
            guard m.isOn, let k = PCKeys.macCode(code) else { return false }
            // The left Alt and Super are the app's and the desktop's: Control's the ST's, and the Alt on the right is its Alternate.
            if [UInt16(kVK_Option), UInt16(kVK_Command), UInt16(kVK_RightCommand)].contains(k) { return false }
            if PCKeys.modifiers.contains(k) {
                if held.keys.insert(code).inserted { input.modifier(k, down: true) }
                if Int(k) == kVK_RightOption { held.right = true }
                return true
            }
            if state.rawValue & GDK_ALT_MASK.rawValue != 0 && !held.right || state.rawValue & GDK_SUPER_MASK.rawValue != 0 { return false }
            guard input.keyDown(k, characters: PCKeys.text(value), plain: PCKeys.value(code).flatMap(PCKeys.text)) else { return false }
            held.keys.insert(code)
            return true
        }
        let up = { (code: UInt32) in
            guard held.keys.remove(code) != nil, let k = PCKeys.macCode(code) else { return }
            if PCKeys.modifiers.contains(k) { input.modifier(k, down: false) } else { input.keyUp(k) }
            if Int(k) == kVK_RightOption { held.right = false }
        }
        (press, letGo) = (down, up)
        keys.onPressed(down)
        keys.onReleased { _, code, _ in up(code) }
        a.add(keys)
        let focus = FocusController()
        focus.onLeave { (held.keys, held.right) = ([], false); capture(false); input.releaseKeys() }
        a.add(focus)
        mouse(a)
        return a
    }
    /// What the keyboard does, for the tests too.
    private(set) static var press: ((UInt32, UInt32, GdkModifierType) -> Bool)?, letGo: ((UInt32) -> Void)?
    private final class Held { var keys: Set<UInt32> = [], right = false }
}

extension Widget {
    /// In something that fills the space it's given, with a style.
    @MainActor func wrapped(_ style: String) -> Widget { Box(.vertical) { self.expand(vertical: true) }.expand().style(style) }
}

/// The last minute, as pictures to go back to.
@MainActor
enum RewindDialog {
    static func show(over w: Window) {
        let m = Machine.shared, wasPaused = m.paused
        m.pause()
        Task { @MainActor in
            let size = ST.thumbnailSize
            let r = try? await m.host?.answer({ s -> (UInt64, [(UInt64, [UInt32])], Double) in
                let n = (s.object("timeline")["snapshots"] as? [Any])?.count ?? 0
                return (s.now, (0..<n).map { let t = s.thumbnail($0); return (t.at, t.pixels) }, Double(s.hz))
            })
            // (It may have been thought better of.)
            guard m.showingTimeline else { if !wasPaused { m.resume() }; return }
            let (now, all, hz) = r ?? (0, [], 1)
            let shots = all.compactMap { s in CGImage.pixels(s.1, width: size.width, height: size.height).map { (at: s.0, image: $0) } }
            present(over: w, shots, now, hz, wasPaused)
        }
    }

    private static func present(over w: Window, _ shots: [(at: UInt64, image: CGImage)], _ now: UInt64, _ hz: Double, _ wasPaused: Bool) {
        let m = Machine.shared, big = DotView(), when = Label("", style: "dim-label", "numeric")
        var chosen = max(0, shots.count - 1), went = false
        let step = max(1, shots.count / 12), strip = Box(.horizontal, spacing: 2).homogeneous()
        var little: [(Int, DrawingArea)] = []
        // (They're of a monitor, which is four by three.)
        big.shape = 4.0 / 3 * Double(ST.thumbnailSize.height) / Double(ST.thumbnailSize.width)
        let slider = Scale(value: Double(chosen), range: 0...Double(max(1, shots.count - 1))) { pick(Int($0)) }.drawValue(false).accessibleLabel("When")
        func pick(_ n: Int) {
            guard shots.indices.contains(n) else { return }
            chosen = n
            big.show(shots[n].image)
            when.text = String(format: "%.1f seconds ago", Double(now - shots[n].at) / hz)
            little.forEach { $0.1.queueDraw() }
        }
        for n in stride(from: 0, to: shots.count, by: step) {
            let i = PlatformImage(shots[n].image)
            let d = DrawingArea(width: 40, height: 34) { c, w, h in
                // (With only a few, there's more room than they need.)
                let wide = min(Double(w), Double(h) * 40 / 34), tall = wide * 34 / 40, x = (Double(w) - wide) / 2, y = (Double(h) - tall) / 2
                c.image(i, x: x, y: y, width: wide, height: tall)
                if abs(n - chosen) < step / 2 + 1 { c.accent(); c.rectangle(x + 1, y + 1, wide - 2, tall - 2); c.stroke(width: 2) }
            }
            d.onClick { _, _, _ in slider.value = Double(n); pick(n) }
            little.append((n, d))
            strip.append(d)
        }
        big.area.size(width: 480, height: 380)
        pick(chosen)
        let go = Button("Go Back Here").style("suggested-action"), cancel = Button("Cancel")
        let content: Widget = shots.isEmpty ? StatusPage(icon: "media-seek-backward-symbolic", title: "Nothing to go back to yet", description: "Play for a moment first.")
            : Box(.vertical, spacing: 12) { big.area; strip; slider; when }.margin(horizontal: 18, vertical: 12)
        go.isEnabled = !shots.isEmpty
        let d = Dialog(title: "Rewind", content: ToolbarView(content: content).top(HeaderBar().showsWindowButtons(start: false, end: false).start(cancel).end(go)), width: 620)
        cancel.onClicked { d.close() }
        go.onClicked {
            went = true
            let at = shots[chosen].at
            m.host?.send { _ = try? $0.command("go_to", ["at": at]) }
            d.close()
        }
        d.onClosed {
            m.showingTimeline = false
            if went || !wasPaused { m.resume() }
        }
        d.defaultWidget(go)
        d.present(over: w)
        d.track { if !m.showingTimeline { d.close() } }
    }
}
