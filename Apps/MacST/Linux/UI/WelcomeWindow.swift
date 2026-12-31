import STKit
import CGtk
import Foundation

/// The first thing MacST shows (unless Preferences says otherwise): its
/// three parts, the ST, the Game Library and the debugger, and things
/// worth trying.
@MainActor
enum WelcomeWindow {
    private static var m: Machine { .shared }
    private static func go(_ run: () -> Void) { run(); Windows.close(.welcome) }

    static func make() -> Window {
        let hero = Box(.horizontal, spacing: 32) {
            Box(.vertical, spacing: 12) {
                Label("Welcome to", style: "title-2", "dim-label").xalign(0)
                Label(App.name, style: "hero").xalign(0)
                Label("Every ST from the 520 to the Mega STE, on your computer. Put a disc in, or take the whole machine apart while it runs.", style: "title-4", "dim-label").xalign(0).wrap().maxWidthChars(48)
                Art.stripe().align(horizontal: GTK_ALIGN_START).margin(top: 4)
            }.expand(horizontal: true).align(vertical: GTK_ALIGN_CENTER)
            LiveScreen.make().align(vertical: GTK_ALIGN_CENTER)
        }
        let cards = Box(.horizontal, spacing: 18) {
            card("first", "The ST", "Its chips, clock for clock. A 520ST with a floppy drive, or a Mega STE with a hard disc and the paper-white monitor: yours to configure. Rewind when it goes wrong.", Art.floppies()) {
                if let g = GameLibrary.shared.recent.first { Button("Play \(g.title)") { go { m.open(g.url) } }.tooltip("What you played last, from the start") }
                Button("Open a Disc or Program…") { m.openFile() }.tooltip("ST, MSA, STX, DIM, ZIP or LHA, a hard disc, an ST program, or 68000 source")
                Button("Add ROMs…") { Windows.open(.roms) }.tooltip("Add TOS ROMs you own: files, folders or archives")
                Button("Switch On") { go { Windows.open(.console) } }.style("first").tooltip("With nothing in the drive")
            }
            card("second", "Game Library", "Drag in your discs, or a whole folder of them, and they’re sorted, named and ready, each on the machine it wants. With new programs to try, and a Top 25 to look out in the loft.", Art.covers()) {
                Button("Browse Games") { go { Windows.open(.library) } }.style("second")
            }
            card("third", "The Debugger", "Step forwards, or backwards, through 68000. Watch memory, hide a bitplane, silence a voice, and see what was changed on every line of the picture.", Art.code()) {
                Button("Look at the Chips") { go { Windows.open(.console); Windows.open(.chips) } }
                Button("Open the Debugger") { go { Windows.open(.console); Windows.open(.debugger) } }.style("third")
            }
        }.homogeneous()
        let explore = Box(.horizontal, spacing: 12) {
            tile("network-server-symbolic", "Let an AI drive", "Connect an agent with MCP") { Windows.open(.agentSetup) }
            tile("video-display-symbolic", "Rasters", "What it can do, pushed") { if let u = Included.all[0].url { go { m.open(u) } } }
            tile("application-x-firmware-symbolic", "Build your own ST", "Seven models, and what goes in them") { Windows.open(.configure) }
            tile("starred-symbolic", "What’s new in \(WhatsNew.version)", "Everything in this version", new: WhatsNew.unseen) { Windows.open(.whatsNew) }
        }.homogeneous()
        let all = LaunchScreen.allCases
        let launch = DropDown(all.map(\.title), selected: all.firstIndex(of: LaunchScreen.preference) ?? 0) { AppSettings.store.set(all[$0].rawValue, forKey: LaunchScreen.key) }
        let footer = Box(.horizontal, spacing: 10) {
            Label("When \(App.name) opens, show", style: "dim-label")
            launch
            Spacer()
            Label("Menu ▸ Welcome to \(App.name) brings this back.", style: "dim-label")
        }
        let body = Box(.vertical, spacing: 24) { hero; cards; Label("Things to Try", style: "heading", "dim-label").xalign(0); explore; footer }.margin(top: 0, bottom: 22, start: 36, end: 36)
        let w = toolWindow("Welcome to \(App.name)", 1080, 1010, header: HeaderBar(title: Label("")), ScrolledWindow(body, horizontal: GTK_POLICY_NEVER).expand())
        w.style("home")
        // (It's dark whatever the rest of the desktop is.)
        w.minimumSize(width: 900, height: 480)
        body.onDropFiles { u, _, _ in
            guard let f = u.first(where: Machine.canOpen) else { return false }
            go { m.open(f) }
            return true
        }
        // Something chosen from here has been started.
        let before = m.timesOn
        w.track { if m.timesOn != before { MainLoop.after(0) { w.close() } } }
        return w
    }

    private static func card(_ style: String, _ title: String, _ blurb: String, _ art: Widget, @WidgetList _ actions: () -> [Widget]) -> Widget {
        Box(.vertical, spacing: 12) {
            art.size(height: 132)
            Label(title, style: "title-2").xalign(0)
            Label(blurb, style: "dim-label").xalign(0).wrap().align(vertical: GTK_ALIGN_START).expand(vertical: true)
            Box(.vertical, spacing: 8, actions)
        }.style("home-card", style)
    }
    private static func tile(_ icon: String, _ title: String, _ detail: String, new: Bool = false, _ run: @escaping () -> Void) -> Widget {
        Button(child: Box(.horizontal, spacing: 12) {
            Icon(icon, size: 22)
            Box(.vertical, spacing: 2) { Label(title, style: "heading").xalign(0).ellipsize(); Label(detail, style: "caption", "dim-label").xalign(0).ellipsize() }.expand(horizontal: true)
            if new { Label("New", style: "new").align(vertical: GTK_ALIGN_CENTER) }
        }, run).style("explore")
    }
}

/// Something that moves, drawn so many times a second while it can be seen.
@MainActor
func moving(_ width: Int32, _ height: Int32, _ perSecond: Double, _ draw: @escaping @MainActor (Cairo, Double, Double, Double) -> Void) -> DrawingArea {
    let from = Date.now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600), started = CACurrentMediaTime()
    let d = DrawingArea(width: width, height: height) { c, w, h in draw(c, w, h, from + CACurrentMediaTime() - started) }
    var last = 0.0
    d.onTick { _ in
        let t = CACurrentMediaTime()
        if t - last >= 1 / perSecond - 0.004 { last = t; d.queueDraw() }
        return true
    }
    return d.canTarget(false)
}

/// An ST, really running: the demo that comes with MacST, on a monitor.
@MainActor
enum LiveScreen {
    private final class Running { var host: EmulatorHost? }
    static func make() -> Widget {
        let r = Running()
        let d = moving(408, 310, 50) { c, w, h, _ in
            c.roundedRectangle(0, 0, w, h, radius: 19)
            c.shade((0, 0), (0, h), [(Paint(0.3, 0.3, 0.3), 1), (Paint(0.17, 0.17, 0.17), 1)])
            c.save()
            c.roundedRectangle(11, 11, w - 22, h - 22, radius: 12)
            c.clip()
            c.color(0, 0, 0); c.rectangle(11, 11, w - 22, h - 22); c.fill()
            if let i = r.host?.published.picture.image() { c.image(PlatformImage(i), x: 11, y: 11, width: w - 22, height: h - 22) }
            c.color(0, 0, 0, 0.28)
            for y in stride(from: 11.0, to: h - 11, by: 2) { c.rectangle(11, y, w - 22, 0.7) }
            c.fill()
            c.restore()
            c.roundedRectangle(11, 11, w - 22, h - 22, radius: 12); c.color(1, 1, 1, 0.12); c.stroke(width: 1)
        }
        d.accessibleLabel("An ST running a demo with colour bars and a scrolling message")
        d.onMap {
            guard r.host == nil, let u = Included.all[0].url, let st = try? ST(machine: MachineSetup(["rom": "emutos"]).description(roms: AppSettings.roms)) else { return }
            _ = try? st.command("options", ["rewind": false])
            _ = try? st.command("open", ["path": u.path])
            let h = EmulatorHost(st: st, sound: false)
            r.host = h
            Task { @MainActor in
                // Quickly past the system starting, to the demo.
                h.isUnlimited = true
                while r.host === h, h.published.now < UInt64(9.5 * h.published.hz) || h.published.hz < 1000 { try? await Task.sleep(for: .milliseconds(50)) }
                h.isUnlimited = false
            }
        }
        d.onUnmap { r.host?.shutDown(); r.host = nil }
        return d
    }
}

@MainActor
private enum Art {
    private static func back(_ c: Cairo, _ w: Double, _ h: Double, _ a: Paint, _ b: Paint, _ over: (Double, Double) = (0.42, 0.08)) {
        c.roundedRectangle(0, 0, w, h, radius: 12)
        c.clip()
        c.rectangle(0, 0, w, h)
        c.shade((0, 0), (w, h), [(a, over.0), (b, over.1)])
    }
    /// A stripe of colours, as timer B would do it.
    static func stripe() -> Widget {
        DrawingArea(width: 210, height: 7) { c, w, h in
            c.roundedRectangle(0, 0, w, h, radius: h / 2)
            c.shade((0, 0), (w, 0), Look.stripe.map { ($0, 1) })
        }.canTarget(false)
    }
    /// Three 3½-inch discs, from the front.
    static func floppies() -> Widget {
        DrawingArea(width: 200, height: 132) { c, w, h in
            back(c, w, h, Look.blue, Look.red, (0.42, 0.16))
            disc(c, "Workshop", Look.orange, w / 2 - 78, h / 2 + 24, 124, 128, -13)
            disc(c, "Game 1", Paint(0.35, 0.80, 0.95), w / 2 + 78, h / 2 + 26, 124, 128, 10)
            disc(c, "Demos", Paint(1, 0.36, 0.56), w / 2, h / 2 + 14, 128, 132, 0)
        }.canTarget(false)
    }
    private static func disc(_ c: Cairo, _ label: String, _ colour: Paint, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ turned: Double) {
        c.save()
        c.translate(x, y)
        cairo_rotate(c.context, turned * .pi / 180)
        c.translate(-w / 2, -h / 2)
        for i in 1...4 { c.color(0, 0, 0, 0.09); c.roundedRectangle(-Double(i), 3 - Double(i), w + 2 * Double(i), h + 2 * Double(i), radius: w * 0.04 + Double(i)); c.fill() }
        c.roundedRectangle(0, 0, w, h, radius: w * 0.04)
        c.shade((0, 0), (0, h), [(Paint(0.2, 0.24, 0.4), 1), (Paint(0.1, 0.12, 0.22), 1)])
        // The shutter.
        let sw = w * 0.56, sx = (w - sw) / 2
        c.roundedRectangle(sx, 0, sw, h * 0.33, radius: 2)
        c.shade((sx, 0), (sx + sw, 0), [(Paint(0.82, 0.82, 0.82), 1), (Paint(0.58, 0.58, 0.58), 1), (Paint(0.78, 0.78, 0.78), 1)])
        c.color(0.16, 0.16, 0.16); c.roundedRectangle(sx + sw - w * 0.21, h * 0.05, w * 0.13, h * 0.23, radius: 1); c.fill()
        // The label.
        let lw = w * 0.78, lx = (w - lw) / 2, ly = h * 0.45
        c.color(0.95, 0.95, 0.95); c.roundedRectangle(lx, ly, lw, h * 0.5, radius: 2); c.fill()
        c.paint(colour); c.roundedRectangle(lx, ly, lw, h * 0.12, radius: 2); c.fill()
        let font = "Sans Bold \(Int(w * 0.085))px", s = c.measure(label, font: font)
        c.color(0, 0, 0, 0.75); c.text(label, x: (w - s.width) / 2, y: ly + (h * 0.12 - s.height) / 2, font: font)
        c.color(0, 0, 0, 0.13)
        for i in 0..<3 { c.rectangle(lx + w * 0.05, ly + h * (0.12 + 0.035 * Double(i + 1)) + Double(i), lw - w * 0.1, 1) }
        c.fill()
        c.restore()
    }
    /// Some covers, fanned out: the user's own, or the Classics'.
    static func covers() -> Widget {
        let l = GameLibrary.shared, mine = l.games.filter { l.cover($0) != nil }.prefix(5)
        let all: [Cover.What] = mine.count >= 5 ? mine.map { .of($0) } : [7, 3, 0, 11, 14].map { .of(Classic.all[$0]) }
        return DrawingArea(width: 200, height: 132) { c, w, h in
            back(c, w, h, Look.green, Paint(0.2, 0.7, 0.7), (0.32, 0.05))
            for i in [0, 4, 1, 3, 2] {
                let place = Double(i) - 2
                c.save()
                c.translate(w / 2 + place * 42, h / 2 + 56 + abs(place) * 7)
                cairo_rotate(c.context, place * 9 * .pi / 180)
                c.translate(-40, -100)
                c.color(0, 0, 0, 0.35); c.roundedRectangle(-2, 0, 84, 104, radius: 7); c.fill()
                c.roundedRectangle(0, 0, 80, 100, radius: 5)
                c.clip()
                Cover.draw(c, all[i], 80, 100)
                c.restore()
            }
        }.canTarget(false)
    }
    /// Code scrolling past a breakpoint.
    private static let lines = ["move.l  #vbl,$70.w", "move.b  #1,$fffffa21.w", "move.b  #8,$fffffa1b.w", "moveq   #7,d7", "bsr     draw", "cmp.w   ticks,d0", "beq.s   .wait", "move.l  (a0)+,$ffff8240.w", "bclr    #0,$fffffa0f.w", "dbra    d7,.next", "movem.l (sp)+,d0-a6", "rte"]
    static func code() -> Widget {
        moving(200, 132, 4) { c, w, h, t in
            back(c, w, h, Look.blue, Paint(0.2, 0.7, 0.7), (0.36, 0.04))
            for row in 0..<7 {
                let i = (Int(t / 0.8) + row) % lines.count, y = h / 2 + (Double(row) - 3.5) * 18, font = "Monospace 12px"
                if row == 3 { c.paint(Look.blue); c.rectangle(0, y, w, 18); c.fill() }
                if i == 5 { c.color(1, 0.25, 0.25); c.circle(16, y + 9, radius: 4); c.fill() }
                c.color(1, 1, 1, 0.35); c.text(String(format: "%06X", 0x21A40 + i * 4), x: 28, y: y + 1, font: font)
                c.color(1, 1, 1, row == 3 ? 1 : 0.85)
                c.text(lines[i], x: 82, y: y + 1, font: font)
            }
        }
    }
}
