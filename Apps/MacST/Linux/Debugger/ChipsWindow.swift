import STKit
import CGtk
import Foundation

/// The chips and the system: the frame and what was changed on its way down,
/// the interrupts, the sound, every register, and what TOS is up to.
@MainActor
enum ChipsWindow {
    enum Tab: String, CaseIterable { case raster = "Raster", video = "Changes", interrupts = "Interrupts", sound = "Sound", registers = "Registers", system = "System" }
    private static var m: Machine { .shared }
    private static var d: DebuggerModel { m.debugger }

    static func make() -> Window { make(.raster) }
    static func make(_ tab: Tab) -> Window {
        let pages: [(String, Widget)] = Tab.allCases.map { t in
            let w: Widget = switch t {
            case .raster: RasterView().widget
            case .video: ChangesView().widget
            case .interrupts: InterruptsView().widget
            case .sound: sound()
            case .registers: RegistersView().widget
            case .system: SystemView().widget
            }
            return (t.rawValue, w)
        }
        let tabs = Tabs(pages, selected: Tab.allCases.firstIndex(of: tab)!), title = WindowTitle("Chips & System")
        let w = toolWindow("Chips & System", 1000, 660, header: HeaderBar(title: title).start(tabs.group), tabs.stack)
        w.minimumSize(width: 860, height: 480)
        w.track { title.subtitle = m.isOn ? m.paused ? "Paused" : "Running" : "The ST’s off"; tabs.stack.isEnabled = m.isOn }
        d.watchers += 1
        d.wantsHardware += 1
        d.refresh()
        w.onDestroy { d.watchers -= 1; d.wantsHardware -= 1 }
        return w
    }

    /// The hardware, whenever there's more of it.
    static func follow(_ w: Widget, _ show: @escaping @MainActor (JSON) -> Void) { w.track { _ = d.hardwareNumber; show(d.hardware) } }
    static func part(_ h: JSON, _ k: String) -> JSON { h[k] as? JSON ?? [:] }
    static func yes(_ v: Any?) -> Bool { v as? Bool ?? false }

    // MARK: At the debugger's side

    static func little() -> Widget {
        let above = FactsView(), below = FactsView()
        var colours: [Int] = []
        let palette = DrawingArea(height: 34) { c, w, h in
            let across = 16, each = w / Double(across), rows = max(1, (colours.count + across - 1) / across), down = h / Double(rows)
            for (n, v) in colours.enumerated() { c.paint(Paint(v)); c.roundedRectangle(Double(n % across) * each + 1, Double(n / across) * down + 1, each - 2, down - 2, radius: 2); c.fill() }
        }.accessibleLabel("The palette")
        let box = Box(.vertical, spacing: 16) {
            Button("All the Chips and the System…").action("app.chips").align(horizontal: GTK_ALIGN_START)
            above.box
            palette
            Box(.vertical, spacing: 5) { Label("Sound", style: "heading").xalign(0); voices(compact: true) }
            below.box
        }
        follow(box) { h in
            let beam = part(h, "beam"), video = part(h, "video"), blt = part(h, "blitter"), disc = part(h, "disc"), keys = part(h, "keyboard")
            above.show([
                Facts("The Beam", [("Line, clock", "\(beam["line"] ?? 0), \(beam["clock"] ?? 0)"), ("Frame", "\(beam["frame"] ?? 0), \(beam["lines"] ?? 0) lines, \(beam["hertz"] ?? 0) Hz")]),
                Facts("Picture", [("Resolution", "\(video["resolution"] ?? ""), \(video["planes"] ?? 0) plane\(video["planes"] as? Int == 1 ? "" : "s")"), ("From", "$\(hexa(u32(video["base"])))"), ("Got to", "$\(hexa(u32(video["counter"])))"),
                                  yes(video["ste"]) ? ("Scroll, line offset", "\(video["scroll"] ?? 0), \(video["lineOffset"] ?? 0)") : nil]),
            ])
            colours = video["colours"] as? [Int] ?? []
            palette.contentSize(height: colours.count > 16 ? 34 : 17)
            palette.queueDraw()
            let l = h["interrupts"] as? [JSON] ?? [], those = { (k: String) in l.filter { yes($0[k]) }.compactMap { $0["name"] as? String }.joined(separator: ", ") }
            below.show([
                timers(h),
                Facts("Interrupts", [("Enabled", those("enabled")), ("Pending", those("pending")), ("Being served", those("serving")), ("Level", "\(h["level"] ?? 0)")]),
                yes(blt["present"]) ? Facts("Blitter", [("Now", yes(blt["busy"]) ? "busy" : "idle"), ("Size", "\(blt["width"] ?? 0) words × \(blt["height"] ?? 0)"), ("So far", "\(blt["blits"] ?? 0) blits, \(blt["words"] ?? 0) words")]) : nil,
                Facts("Drives", (h["floppies"] as? [JSON] ?? []).enumerated().map { n, v in yes(v["fitted"]) ? (Machine.drive(n), "\(yes(v["disc"]) ? "cylinder \(v["cylinder"] ?? 0)" : "empty")\(yes(v["motor"]) ? ", turning" : "")") : nil }
                      + [("Track, sector, side", "\(disc["track"] ?? 0), \(disc["sector"] ?? 0), \(disc["side"] ?? 0)"), ("DMA to", "$\(hexa(u32(disc["dmaAddress"])))"), ("Command, status", String(format: "$%02X $%02X", u32(disc["command"]), u32(disc["status"])))]),
                Facts("Keyboard", [("Mouse", "\(keys["mouse"] ?? "")"), ("Joysticks", "\(keys["joysticks"] ?? "")"), ("Waiting to be read", "\(keys["waiting"] ?? 0) bytes")]),
            ])
        }
        box.onMap { d.wantsHardware += 1; d.refresh() }
        box.onUnmap { d.wantsHardware -= 1 }
        return ScrolledWindow(box.margin(14), horizontal: GTK_POLICY_NEVER)
    }
    /// The MFP's four timers.
    static func timers(_ h: JSON) -> Facts {
        Facts("Timers", (h["timers"] as? [JSON] ?? []).map { t in
            let hz = t["hertz"] as? Double ?? 0
            return ("Timer \(t["name"] ?? "")", "\(t["mode"] ?? ""), \(t["count"] ?? 0) of \(t["reload"] ?? 0)\(hz > 0 ? ", \(hz.formatted(.number.precision(.fractionLength(0...1)))) Hz" : "")")
        })
    }

    // MARK: Sound

    private struct Voice { var name: String, level: Double, about: String, muted: Bool }
    private static func heard(_ h: JSON) -> [Voice] {
        let dma = part(h, "dmaSound")
        var l = (part(h, "sound")["voices"] as? [JSON] ?? []).enumerated().map { n, v in
            let tone = yes(v["tone"]), noise = yes(v["noise"]), envelope = yes(v["envelope"]), volume = v["volume"] as? Int ?? 0
            let level = tone || noise ? envelope ? 1 : Double(volume) / 15 : 0
            let what = [tone ? "\(Int(v["hertz"] as? Double ?? 0)) Hz" : nil, noise ? "noise" : nil].compactMap { $0 }.joined(separator: " + ")
            return Voice(name: ["A", "B", "C"][min(n, 2)], level: level, about: level == 0 ? "off" : what + (envelope ? ", shaped" : ""), muted: yes(v["muted"]))
        }
        if yes(dma["present"]) { l.append(Voice(name: "DMA", level: yes(dma["playing"]) ? 1 : 0, about: yes(dma["playing"]) ? "\(Int(dma["hertz"] as? Double ?? 0)) Hz" : "off", muted: yes(dma["muted"]))) }
        return l
    }
    /// The sound chip's three voices and the STE's samples, to look at and to silence.
    static func voices(compact: Bool) -> Widget {
        let row = Box(.horizontal, spacing: compact ? 5 : 14).homogeneous()
        var bars: [(area: DrawingArea, name: Label, about: Label, button: Button)] = [], now: [Voice] = []
        follow(row) { h in
            now = heard(h)
            if now.count != bars.count {
                row.removeAll()
                bars = now.indices.map { n in
                    let area = DrawingArea(width: 40, height: compact ? 40 : 80) { c, w, h in
                        guard now.indices.contains(n) else { return }
                        c.color(0.5, 0.5, 0.5, 0.2); c.roundedRectangle(0, 0, w, h, radius: 4); c.fill()
                        let up = h * min(1, now[n].level)
                        if up > 0 { if now[n].muted { c.color(0.5, 0.5, 0.5) } else { c.paint(Look.green) }; c.roundedRectangle(0, h - up, w, up, radius: min(4, up / 2)); c.fill() }
                    }
                    let name = Label("", style: "caption-heading"), about = Label("", style: "caption", "dim-label", "numeric").ellipsize()
                    let b = Button(child: Box(.vertical, spacing: 3) { area; name; about }) { d.run("options", ["mutedChannels": now.enumerated().reduce(0) { $0 | ($1.element.muted ? 1 << $1.offset : 0) } ^ 1 << n]) }.style("flat")
                    row.append(b)
                    return (area, name, about, b)
                }
            }
            for (b, v) in zip(bars, now) { b.area.queueDraw(); b.name.text = v.name; b.about.text = v.about; b.name.setStyle("off", v.muted); b.button.accessibleLabel("Voice \(v.name)\(v.muted ? ", silenced" : "")").tooltip(v.about) }
        }
        return Box(.vertical, spacing: 6) { Label("Click a voice to silence it.", style: "caption", "dim-label").xalign(0); row }
    }

    private static func sound() -> Widget {
        let shared = FactsView(), titles = (0..<4).map { _ in Label("", style: "numeric").xalign(0) }
        var scope: [Int8] = []
        let waves = (0..<4).map { n in
            DrawingArea(height: 84) { c, w, h in
                c.color(0.08, 0.08, 0.08); c.roundedRectangle(0, 0, w, h, radius: 8); c.fill()
                guard scope.count == 4 * ST.scopeLength else { return }
                for i in 0..<ST.scopeLength {
                    let x = Double(i) / Double(ST.scopeLength) * w, y = h / 2 - Double(scope[n * ST.scopeLength + i]) / 128 * h / 2
                    if i == 0 { c.move(x, y) } else { c.line(x, y) }
                }
                c.paint(Paint(0.3, 0.85, 0.4))
                c.stroke(width: 1.2)
            }
        }
        let traces = zip(titles, waves).map { t, w in Box(.vertical, spacing: 4) { t; w } }
        let b = Box(.vertical, spacing: 14) {
            Box(.horizontal, spacing: 30) {
                Box(.vertical, spacing: 5) { Label("Voices", style: "heading").xalign(0); voices(compact: false) }.size(width: 420)
                shared.box.size(width: 260).align(vertical: GTK_ALIGN_START)
            }
            traces
        }
        follow(b) { h in
            let s = part(h, "sound"), dma = part(h, "dmaSound"), all = s["voices"] as? [JSON] ?? []
            shared.show([Facts("Shared", [("Noise", "\(Int(s["noiseHertz"] as? Double ?? 0)) Hz"), ("Envelope", "shape \(s["shape"] ?? 0), \((s["envelopeHertz"] as? Double ?? 0).formatted(.number.precision(.fractionLength(0...1)))) Hz")])])
            for (n, v) in all.prefix(3).enumerated() { titles[n].text = "Voice \(["A", "B", "C"][n]): period \(v["period"] ?? 0), \(yes(v["envelope"]) ? "following the envelope" : "volume \(v["volume"] ?? 0)")" }
            traces[3].isVisible = yes(dma["present"])
            titles[3].text = "Samples: $\(hexa(u32(dma["start"]))) to $\(hexa(u32(dma["end"]))), \(Int(dma["hertz"] as? Double ?? 0)) Hz, \(yes(dma["stereo"]) ? "stereo" : "mono")\(yes(dma["repeating"]) ? ", over and over" : "")"
        }
        poll(b, { 40 }, { { $0.scope() } }) { (v: [Int8]) in scope = v; waves.forEach { $0.queueDraw() } }
        return ScrolledWindow(b.margin(20), horizontal: GTK_POLICY_NEVER)
    }
}

/// What sort of thing a write to the video chips changes.
private enum VideoKind: String, CaseIterable {
    case colour = "Colours", address = "Screen address", mode = "Resolution and rate", scroll = "Scrolling"
    init(_ a: UInt32) {
        self = switch a & 0xFFFF {
        case 0x8240..<0x8260: .colour
        case 0x820A, 0x820B, 0x8260, 0x8261: .mode
        case 0x820E, 0x820F, 0x8264, 0x8265: .scroll
        default: .address
        }
    }
    var paint: Paint { switch self { case .colour: Paint(1, 0.85, 0.1); case .address: Paint(0.3, 0.85, 0.4); case .mode: Paint(1, 0.27, 0.23); case .scroll: Ink.cyan } }
}
/// Something written to them, and where the picture had got to.
private struct VideoWrite: Equatable, Sendable {
    var line: Int, clock: Int, address: UInt32, name: String, value: Int, colour: Int?, pc: UInt32, place: String
    init(_ w: JSON) {
        (line, clock) = (w["line"] as? Int ?? 0, w["clock"] as? Int ?? 0)
        (address, name, value, colour) = (u32(w["address"]), w["name"] as? String ?? "", w["value"] as? Int ?? 0, w["colour"] as? Int)
        (pc, place) = (u32(w["pc"]), w["place"] as? String ?? "")
    }
    var kind: VideoKind { VideoKind(address) }
}
@MainActor private func showCode(_ a: UInt32) { Windows.open(.debugger); Machine.shared.debugger.show(a) }

/// The last frame, borders, blanking and all, with a dot wherever a register was written.
@MainActor
private final class RasterView {
    struct Shot: Sendable { var image: CGImage?, lines = 0, clocks = 0, hertz = 0, inside = STKit.Picture.Area(0, 0, 0, 0), width = 0, writes: [VideoWrite] = [], total = 0, hidden = 0 }
    private var shot = Shot(), picture: PlatformImage?, strength = 1.0, at: (line: Int, clock: Int)?
    private let spot = Label("Line and clock", style: "dim-label", "numeric").xalign(0).ellipsize()
    private(set) var widget: Widget!

    init() {
        let area = DrawingArea { [unowned self] c, w, h in draw(c, w, h) }.expand()
        let motion = MotionController()
        motion.onMotion { [unowned self] x, y in
            at = shot.lines == 0 ? nil : (Int(y / Double(area.height) * Double(shot.lines)), Int(x / Double(area.width) * Double(shot.clocks)))
            say()
        }
        motion.onLeave { [unowned self] in at = nil; say() }
        area.add(motion)
        let dots = Scale(value: 1, range: 0...1, step: 0.05) { [unowned self] in strength = $0; area.queueDraw() }.drawValue(false).size(width: 200).accessibleLabel("Dots")
        var counts: [VideoKind: Label] = [:]
        let key = Box(.vertical, spacing: 5) {
            Label("Written This Frame", style: "heading").xalign(0)
            for k in VideoKind.allCases {
                let n = Label("0", style: "numeric", "dim-label")
                let _ = counts[k] = n
                Box(.horizontal, spacing: 8) { DrawingArea(width: 10, height: 10) { c, _, _ in c.paint(k.paint); c.circle(5, 5, radius: 5); c.fill() }.align(vertical: GTK_ALIGN_CENTER); Label(k.rawValue).xalign(0).expand(horizontal: true); n }
            }
        }
        let facts = FactsView()
        var planes: [ToggleButton] = []
        planes = (0..<4).map { n in ToggleButton("\(n + 1)", isOn: true) { [unowned self] on in
            guard on == (shot.hidden >> n & 1 != 0) else { return }
            shot.hidden ^= 1 << n
            Machine.shared.debugger.run("options", ["hiddenPlanes": shot.hidden])
        } }
        let side = Box(.vertical, spacing: 16) {
            key
            Box(.vertical, spacing: 5) {
                Label("Bitplanes", style: "heading").xalign(0)
                Label("Hide any, to see what’s on each.", style: "caption", "dim-label").xalign(0).wrap()
                Box(.horizontal) { planes }.linked()
            }
            facts.box
            Label("The dashes are where the picture is when a program leaves it alone. A colour changed part of the way down lasts from its dot on; and a red dot in just the right place opens the border.", style: "dim-label").xalign(0).wrap()
        }.margin(16)
        let left = Box(.vertical) { area.style("screen"); Box(.horizontal, spacing: 10) { spot.expand(horizontal: true); Label("Dots", style: "dim-label"); dots }.margin(10) }
        widget = Paned(.horizontal, start: left, end: ScrolledWindow(side, horizontal: GTK_POLICY_NEVER).size(width: 250), position: 720).resizes(start: true, end: false).keep(self)
        poll(widget, { 150 }, { { a in
            let p = a.picture(), b = a.object("hardware")["beam"] as? JSON ?? [:], w = a.object("video_writes", ["max": 4000])
            return Shot(image: p.image, lines: p.rows, clocks: b["clocks"] as? Int ?? 512, hertz: b["hertz"] as? Int ?? 50, inside: p.inside, width: p.width,
                        writes: (w["writes"] as? [JSON] ?? []).map { VideoWrite($0) }, total: w["total"] as? Int ?? 0, hidden: a.object("options")["hiddenPlanes"] as? Int ?? 0)
        } }) { [unowned self] (s: Shot) in
            shot = s
            picture = s.image.map { PlatformImage($0) }
            for k in VideoKind.allCases { counts[k]?.text = "\(s.writes.filter { $0.kind == k }.count)" }
            for (n, b) in planes.enumerated() { let on = s.hidden >> n & 1 == 0; if b.isOn != on { b.isOn = on } }
            facts.show([Facts("In All", [("Writes", "\(s.total)")]), Facts("The Frame", [("Lines", "\(s.lines), of \(s.clocks) clocks"), ("A second", "\(s.hertz)")])])
            say()
            area.queueDraw()
        }
    }
    private func say() {
        guard let at else { return spot.text = "Line and clock" }
        let near = shot.writes.filter { $0.line == at.line }.min { abs($0.clock - at.clock) < abs($1.clock - at.clock) }
        spot.text = "Line \(at.line), clock \(at.clock)" + (near.map { ": \($0.name) = $\(String($0.value, radix: 16, uppercase: true)) at \($0.clock)" } ?? "")
    }
    private func draw(_ c: Cairo, _ w: Double, _ h: Double) {
        if let picture { c.image(picture, x: 0, y: 0, width: w, height: h) }
        guard shot.lines > 0, strength > 0 else { return }
        let x = w / Double(max(1, shot.clocks)), y = h / Double(shot.lines)
        for i in shot.writes { c.paint(i.kind.paint, strength); c.circle(Double(i.clock) * x, (Double(i.line) + 0.5) * y, radius: 2.5); c.fill() }
        let i = shot.inside, k = w / Double(max(1, shot.width))
        c.color(1, 1, 1, 0.35 * strength)
        c.dash([4, 4])
        c.rectangle(i.x * k, i.y * y, i.width * k, i.height * y)
        c.stroke(width: 1)
        c.dash([])
    }
}

/// Everything written to the video chips in the last frame, in order, and what wrote it.
@MainActor
private final class ChangesView {
    private var writes: [VideoWrite] = [], held = false
    private(set) var widget: Widget!
    init() {
        let table = Table(), about = Label("", style: "dim-label").xalign(0).expand(horizontal: true)
        table.column("Line", width: 60, alignRight: true) { [unowned self] in "\(writes[$0].line)" }
        table.column("Clock", width: 60, alignRight: true) { [unowned self] in "\(writes[$0].clock)" }
        table.column("Register", width: 200) { [unowned self] in writes[$0].name }
        table.column("Sort", width: 150) { [unowned self] in writes[$0].kind.rawValue }
        table.column("Value", width: 90, monospace: true) { [unowned self] in "$" + String(writes[$0].value, radix: 16, uppercase: true) }
        table.column("Colour", width: 90, monospace: true) { [unowned self] in writes[$0].colour.map { String(format: "#%06X", $0) } ?? "" }
        table.column("By", expand: true, monospace: true) { [unowned self] in writes[$0].place.isEmpty ? "$\(hexa(writes[$0].pc))" : writes[$0].place }
        table.onActivate { [unowned self] in showCode(writes[$0].pc) }
        let hold = ToggleButton("Hold This Frame") { [unowned self] in held = $0 }
        widget = Box(.vertical) {
            Box(.horizontal, spacing: 10) { about; Label("Double-click one to see it in the debugger", style: "caption", "dim-label"); hold }.margin(10)
            ScrolledWindow(table).expand()
        }.keep(self)
        poll(widget, { 400 }, { { a -> ([VideoWrite], Int) in
            let w = a.object("video_writes", ["max": 2000])
            return ((w["writes"] as? [JSON] ?? []).map { VideoWrite($0) }, w["total"] as? Int ?? 0)
        } }) { [unowned self] (w: [VideoWrite], total: Int) in
            guard !held else { return }
            about.text = total == 0 ? "Nothing was written in the last frame" : "\(total) in the last frame"
            if w != writes { writes = w; table.reload(count: w.count) }
        }
    }
}

/// The MFP: sixteen things that can interrupt, and its timers.
@MainActor
private final class InterruptsView {
    struct Row: Equatable { var id: Int, name: String, vector: Int, address: UInt32, enabled: Bool, unmasked: Bool, pending: Bool, serving: Bool }
    private var rows: [Row] = []
    private(set) var widget: Widget!
    init() {
        let table = Table(), timers = FactsView()
        table.column("", width: 40, alignRight: true) { [unowned self] in "\(rows[$0].id)" }
        table.column("Interrupt", expand: true) { [unowned self] in rows[$0].name.prefix(1).uppercased() + rows[$0].name.dropFirst() }
        for (title, width, on) in [("Enabled", 90, { $0.enabled }), ("Let through", 110, { $0.unmasked }), ("Pending", 90, { $0.pending }), ("Being served", 110, { $0.serving })] as [(String, Int32, @MainActor (Row) -> Bool)] {
            table.column(title, width: width) { [unowned self] in on(rows[$0]) ? "●" : "·" }
        }
        table.column("Goes to", width: 110, monospace: true) { [unowned self] in "$\(hexa(rows[$0].address))" }
        table.onActivate { [unowned self] in showCode(rows[$0].address) }
        table.onContextClick { [unowned self] x, y in
            guard let i = table.selectedRows.first, rows.indices.contains(i) else { return }
            let r = rows[i]
            contextMenu(table, x, y, [("Stop When It Happens", { Machine.shared.debugger.run("add_breakpoint", ["kind": "exception", "address": r.vector]) }), ("Show Where It Goes", { showCode(r.address) })])
        }
        widget = Box(.vertical) { ScrolledWindow(table).expand(); Separator(); timers.box.size(width: 440).margin(16).align(horizontal: GTK_ALIGN_START) }.keep(self)
        ChipsWindow.follow(widget) { [unowned self] h in
            let new = (h["interrupts"] as? [JSON] ?? []).map { r in
                let on = { (k: String) in r[k] as? Bool == true }
                return Row(id: r["number"] as? Int ?? 0, name: r["name"] as? String ?? "", vector: r["vector"] as? Int ?? 0, address: u32(r["address"]), enabled: on("enabled"), unmasked: on("unmasked"), pending: on("pending"), serving: on("serving"))
            }
            if new != rows { let kept = table.selectedRows, count = rows.count; rows = new; if count == new.count { table.refresh() } else { table.reload(count: new.count); table.select(kept) } }
            timers.show([ChipsWindow.timers(h)])
        }
    }
}

@MainActor
private final class RegistersView {
    private var all: [DebuggerModel.Custom] = [], search = ""
    private var shown: [String] = [], values: [UInt32: Label] = [:]
    private(set) var widget: Widget!
    init() {
        let wall = FlowBox(spacing: 3, minColumns: 2, maxColumns: 6)
        gtk_flow_box_set_homogeneous(cast(wall.widget), 1)
        let find = SearchEntry(placeholder: "Find a register") { [unowned self] in search = $0; fill(wall) }
        widget = Box(.vertical) { find.margin(10); ScrolledWindow(wall.margin(horizontal: 16, vertical: 6).align(vertical: GTK_ALIGN_START), horizontal: GTK_POLICY_NEVER).expand() }.keep(self)
        poll(widget, { 300 }, { { a in a.list("custom_registers").map { DebuggerModel.Custom(name: $0["name"] as? String ?? "", address: UInt32($0["address"] as? Int ?? 0), value: UInt32($0["value"] as? Int ?? 0), size: $0["size"] as? Int ?? 2) } } }) { [unowned self] (new: [DebuggerModel.Custom]) in
            let was = Dictionary(all.map { ($0.address, $0.value) }, uniquingKeysWith: { a, _ in a })
            all = new
            fill(wall)
            for r in new { values[r.address]?.setStyle("changed", was[r.address].map { $0 != r.value } ?? false) }
        }
    }
    private func fill(_ wall: FlowBox) {
        let l = all.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }, names = l.map { "\($0.address) \($0.name)" }
        if names != shown {
            (shown, values) = (names, [:])
            wall.set(l.map { r in
                let v = Label("", style: "mono"), row = Box(.horizontal, spacing: 8) { Label(String(format: "%04X", r.address & 0xFFFF), style: "mono", "dim-label"); Label(r.name, style: "mono", "dim-label").xalign(0).ellipsize().expand(horizontal: true); v }.size(width: 170)
                row.onContextClick { x, y in contextMenu(row, x, y, [("Stop When It’s Written", { Machine.shared.debugger.run("add_breakpoint", ["kind": "write", "address": r.address, "length": r.size]) })]) }
                values[r.address] = v
                return row
            })
        }
        for r in l { values[r.address]?.text = String(format: r.size == 1 ? "%02X" : r.size == 4 ? "%08X" : "%04X", r.value) }
    }
}

/// What TOS knows about: programs, memory, cookies, and the vectors that have been taken.
@MainActor
private final class SystemView {
    enum Part: String, CaseIterable { case programs = "Programs", memory = "Memory", cookies = "Cookies", vectors = "Vectors" }
    struct Row: Equatable, Sendable { var address: UInt32, name: String, detail: String, more: String }
    private var part = Part.programs, rows: [Row] = []
    private(set) var widget: Widget!
    init() {
        let table = Table(), about = Label("", style: "dim-label").xalign(1).ellipsize().expand(horizontal: true), none = StatusPage(icon: "folder-symbolic", title: "Nothing there", description: "").compact().canTarget(false)
        table.column("Name", width: 180) { [unowned self] in rows[$0].name }
        table.column("At", width: 110, monospace: true) { [unowned self] in "$\(hexa(rows[$0].address))" }
        table.column("", expand: true) { [unowned self] in rows[$0].detail }
        table.column(" ", expand: true) { [unowned self] in rows[$0].more }
        func take(_ r: [Row]) {
            if r != rows { rows = r; table.reload(count: r.count) }
            none.isVisible = r.isEmpty
            none.detail = part == .programs ? "No program’s running, or a game’s taken over the machine." : "There’s none, or a game’s taken over the machine."
        }
        let which = ToggleGroup(Part.allCases.map(\.rawValue)) { [unowned self] in part = Part.allCases[$0]; take([]) }
        widget = Box(.vertical) { Box(.horizontal, spacing: 12) { which; about }.margin(10); Overlay(ScrolledWindow(table).expand()) { none } }.keep(self)
        take([])
        poll(widget, { 350 }, { [unowned self] in
            let p = part
            return { a -> (Part, [Row], String) in
                let s = try a.command("system") as? JSON ?? [:]
                return (p, Self.rows(p, s), s.isEmpty ? "" : "\(s["name"] ?? "") · drives \(s["drives"] ?? "") · screen at $\(hexa(u32(s["screen"])))")
            }
        }) { [unowned self] (p: Part, r: [Row], s: String) in
            // (Something else may have been asked for since.)
            guard p == part else { return }
            about.text = s
            take(r)
        }
    }
    nonisolated private static func rows(_ p: Part, _ s: JSON) -> [Row] {
        (s[p.rawValue.lowercased()] as? [JSON] ?? []).map { r in
            switch p {
            case .programs:
                let k = { (n: String) in "\(n.dropLast(4)) \((r[n] as? Int ?? 0).formatted())" }
                return Row(address: u32(r["basePage"]), name: r["running"] as? Bool == true ? "Running" : "Its parent", detail: [k("textSize"), k("dataSize"), k("bssSize")].joined(separator: ", "), more: "\(r["command"] ?? "")")
            case .memory:
                let free = r["free"] as? Bool == true
                return Row(address: u32(r["from"]), name: free ? "Free" : "Taken", detail: "\((r["size"] as? Int ?? 0).formatted()) bytes", more: free ? "" : "by the program at $\(hexa(u32(r["owner"])))")
            case .cookies:
                return Row(address: u32(r["value"]), name: r["name"] as? String ?? "", detail: "\(r["value"] ?? 0)", more: "")
            case .vectors:
                return Row(address: u32(r["address"]), name: "\(r["name"] ?? "")", detail: "vector \(r["vector"] ?? 0)", more: "")
            }
        }
    }
}
