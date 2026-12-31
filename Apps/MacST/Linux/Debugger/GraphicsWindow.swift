import STKit
import CGtk
import Foundation

/// Memory as pictures: find the sprites, fonts and screens in a game.
@MainActor
enum GraphicsWindow {
    static func make() -> Window { GraphicsView().window }
}

@MainActor
private final class GraphicsView {
    enum Layout: String, CaseIterable { case words = "A word of each in turn", planes = "One after another", lines = "Line by line" }
    private var m: Machine { .shared }
    private var address: UInt32 = 0, planes = 4, across = 40, down = 200, gap = 0, layout = Layout.words, own = true, zoom = 2.0
    private var over: String?
    private let picture = DotView(), field = EntryRow("Address, symbol or expression", text: "$0"), under = ActionRow("Under the pointer", subtitle: "—")
    private let counts: [SpinRow], layouts: ComboRow
    private(set) var window: Window!

    init() {
        weak var me: GraphicsView?
        counts = [SpinRow("Planes", value: 4, range: 1...4) { me?.planes = Int($0); me?.shape() },
                  SpinRow("Pixels across", value: 320, range: 16...1280, step: 16) { me?.across = Int($0) / 8; me?.shape() },
                  SpinRow("Lines", value: 200, range: 8...1024, step: 8) { me?.down = Int($0) },
                  SpinRow("Bytes between lines", value: 0, range: 0...512, step: 2) { me?.gap = Int($0) }]
        layouts = ComboRow("Planes are", items: Layout.allCases.map(\.rawValue)) { me?.layout = Layout.allCases[$0] }
        linux_preferences_combo_row_full_labels(cast(layouts.widget))
        me = self
        picture.zoom = 2
        func move(_ title: String, _ by: @escaping () -> Int, _ back: String, _ on: String) -> ActionRow {
            let row = ActionRow(title)
            for (icon, way, help) in [("go-previous-symbolic", -1, back), ("go-next-symbolic", 1, on)] { row.suffix(Button(icon: icon) { [unowned self] in self.move(way * by()) }.style("flat").tooltip(help).align(vertical: GTK_ALIGN_CENTER)) }
            return row
        }
        let page = PreferencesPage {
            PreferencesGroup {
                ButtonRow("What’s on the Screen") { [unowned self] in screen() }
                field
                move("A page", { [unowned self] in line * down * (layout == .lines ? planes : 1) }, "Back a page", "On a page")
                move("A line", { [unowned self] in line }, "Back a line", "On a line")
                move("A word", { 2 }, "Back a word", "On a word")
            }
            PreferencesGroup { counts[0]; layouts; counts[1]; counts[2]; counts[3]; SwitchRow("The screen’s colours", isOn: true) { me?.own = $0 } }
            PreferencesGroup {
                ActionRow("Zoom").suffix(Scale(value: 2, range: 1...8, step: 0.5) { me?.zoom = $0; me?.shape() }.drawValue(false).size(width: 150).accessibleLabel("Zoom"))
                under
            }
        }
        field.object.on("entry-activated") { me?.go() }
        let left = ScrolledWindow(picture.area.align(horizontal: GTK_ALIGN_CENTER, vertical: GTK_ALIGN_CENTER).margin(16)).expand().style("screen")
        let both = Paned(.horizontal, start: left, end: page.size(width: 310), position: 660).resizes(start: true, end: false).expand()
        window = toolWindow("Graphics", 1000, 660, header: HeaderBar().end(Button(icon: "edit-copy-symbolic") { [unowned self] in if let i = picture.image?.png { Clipboard.setPNG(i) } }.tooltip("Copy the picture")), both)
        window.minimumSize(width: 760, height: 460)
        window.keep(self)
        window.track { [unowned self] in both.isEnabled = m.isOn }
        let motion = MotionController()
        motion.onMotion { [unowned self] x, y in
            over = picture.dot(x, y).map { "$\(hexa(place(0, $0.y) + UInt32(layout == .words ? $0.x / 16 * 2 * planes + $0.x / 8 % 2 : $0.x / 8)))" }
            under.subtitle = over ?? "—"
        }
        motion.onLeave { [unowned self] in over = nil; under.subtitle = "—" }
        picture.area.add(motion)
        picture.area.tooltip("Click to copy the address").onClick { [unowned self] _, _, _ in if let over { Clipboard.setText(over) } }
        screen()
        poll(both, { 100 }, { [unowned self] in ask() }) { [unowned self] (i: CGImage?) in if let i { picture.show(i) } }
    }

    /// Medium resolution's dots are twice as tall as they're wide.
    private func shape() { picture.shape = across > 60 && planes > 1 ? 0.5 : 1; picture.zoom = zoom }
    private func move(_ n: Int) {
        address = UInt32(clamping: max(0, Int(address) + n))
        field.text = "$" + hexa(address)
    }
    private func go() {
        let e = field.text
        m.host?.send { s in
            let v = u32(s.object("evaluate", ["expression": e])["value"])
            Task { @MainActor [weak self] in self?.address = v & ~1 }
        }
    }
    /// What the video chip's showing.
    private func screen() {
        m.host?.send { s in
            let v = s.object("hardware")["video"] as? JSON ?? [:]
            let n = v["planes"] as? Int ?? 4, bytes = v["bytes"] as? Int ?? 160, plain = n == 4 ? 40 : 80
            let (base, mono) = (u32(v["base"]), v["mono"] as? Bool == true)
            Task { @MainActor [weak self] in
                guard let self else { return }
                (planes, across, down, gap, layout) = (n, plain, mono ? 400 : 200, max(0, bytes - plain * n), .words)
                for (r, v) in zip(counts, [planes, across * 8, down, gap]) { r.value = Double(v) }
                layouts.selected = 0
                address = base
                field.text = "$" + hexa(base)
                shape()
            }
        }
    }
    /// From one line to the next.
    private var line: Int { layout == .words ? across * planes + gap : across + gap }
    /// Where a line of a plane starts.
    private func place(_ plane: Int, _ y: Int) -> UInt32 {
        switch layout {
        case .words: address &+ UInt32(plane * 2 + y * line)
        case .planes: address &+ UInt32(plane * line * down + y * line)
        case .lines: address &+ UInt32((y * planes + plane) * line)
        }
    }

    private func ask() -> @Sendable (ST) throws -> CGImage? {
        let (a, h, n, own, words) = (across, down, planes, own, layout == .words)
        let rows = (0..<h).map { y in (0..<n).map { place($0, y) } }
        return { s in
            let v = s.object("hardware")["video"] as? JSON ?? [:]
            let c = own ? v["mono"] as? Bool == true ? (v["palette"] as? [Int])?.first.map { $0 & 1 == 1 ? [0xFFFFFF, 0] : [0, 0xFFFFFF] } ?? [] : v["colours"] as? [Int] ?? [] : []
            let most = 1 << n
            var rgb = (0..<most).map { i in let g = UInt32(i * 255 / max(1, most - 1)); return 0xFF00_0000 | g << 16 | g << 8 | g }
            if own { for i in 0..<min(most, c.count) { rgb[i] = 0xFF00_0000 | UInt32(c[i] & 0xFF) << 16 | UInt32(c[i] & 0xFF00) | UInt32(c[i] >> 16 & 0xFF) } }
            var px = [UInt32](repeating: 0, count: a * 8 * h)
            for (y, l) in rows.enumerated() {
                let b = l.map { s.peek($0, words ? a * n : a) }
                for x in 0..<(a * 8) {
                    var v = 0
                    for p in 0..<n { v |= Int(b[p][words ? (x >> 4) * 2 * n + (x >> 3 & 1) : x >> 3] >> UInt8(7 - (x & 7)) & 1) << p }
                    px[y * a * 8 + x] = rgb[v]
                }
            }
            return CGImage.pixels(px, width: a * 8, height: h)
        }
    }
}
