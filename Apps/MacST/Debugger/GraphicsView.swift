import STKit
import SwiftUI

/// Memory as pictures: find the sprites, fonts and screens in a game.
struct GraphicsView: View {
    enum Layout: String, CaseIterable, Identifiable { case words = "A word of each in turn", planes = "One after another", lines = "Line by line"; var id: Self { self } }
    @State private var machine = Machine.shared
    @State private var address: UInt32 = 0
    @State private var field = "$0"
    @State private var planes = 4
    @State private var across = 40
    @State private var down = 200
    @State private var gap = 0
    @State private var layout = Layout.words
    @State private var ownColours = true
    @State private var zoom = 2.0
    @State private var image: CGImage?
    @State private var over: String?

    var body: some View {
        HSplitView {
            ScrollView([.horizontal, .vertical]) {
                if let image {
                    Image(decorative: image, scale: 1).resizable().interpolation(.none)
                        .frame(width: Double(across * 8) * zoom / (isNarrow ? 2 : 1), height: Double(down) * zoom)
                        .onContinuousHover { p in
                            if case .active(let at) = p {
                                let x = Int(at.x / (8 * zoom / (isNarrow ? 2 : 1))), y = Int(at.y / zoom)
                                over = x >= 0 && y >= 0 && x < across && y < down ? "$\(hexa(place(0, y) + UInt32(layout == .words ? x / 2 * 2 * planes + x % 2 : x)))" : nil
                            } else { over = nil }
                        }
                        .onTapGesture { if let over { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(over, forType: .string) } }
                        .padding(16)
                        .accessibilityLabel("Memory from \(field) as a picture")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(white: 0.12))
            Form {
                Section {
                    Button("What’s on the Screen") { screen() }
                    TextField("Address", text: $field).onSubmit { go() }
                    HStack {
                        Text("A page"); Spacer()
                        Button("◀︎") { move(-page) }.help("Back a page")
                        Button("▶︎") { move(page) }.help("On a page")
                    }
                    HStack { Text("A line"); Spacer(); Button("−") { move(-line) }; Button("+") { move(line) } }
                    HStack { Text("A word"); Spacer(); Button("−") { move(-2) }; Button("+") { move(2) } }
                }
                Section {
                    Stepper("Planes: \(planes)", value: $planes, in: 1...4)
                    Picker("Planes are", selection: $layout) { ForEach(Layout.allCases) { Text($0.rawValue).tag($0) } }
                    Stepper("Pixels across: \(across * 8)", value: $across, in: 2...160, step: 2)
                    Stepper("Lines: \(down)", value: $down, in: 8...1024, step: 8)
                    Stepper("Bytes between lines: \(gap)", value: $gap, in: 0...512, step: 2)
                    Toggle("The screen’s colours", isOn: $ownColours)
                }
                Section { Slider(value: $zoom, in: 1...8) { Text("Zoom") }; LabeledContent("Under the pointer", value: over ?? "—") }
            }
            .formStyle(.grouped).frame(minWidth: 270, idealWidth: 290, maxWidth: 330)
        }
        .frame(minWidth: 740, minHeight: 460)
        .navigationTitle("Graphics")
        .toolbar { Button { copy() } label: { Label("Copy", systemImage: "doc.on.doc") }.help("Copy the picture") }
        .disabled(!machine.isOn)
        .task { screen(); while !Task.isCancelled { await draw(); try? await Task.sleep(for: .milliseconds(100)) } }
    }

    /// Medium resolution's dots are twice as tall as they're wide.
    private var isNarrow: Bool { across > 60 && planes > 1 }
    private var page: Int { line * down * (layout == .lines ? planes : 1) }
    private func move(_ n: Int) {
        address = UInt32(clamping: max(0, Int(address) + n))
        field = "$" + hexa(address)
    }
    private func go() {
        let e = field
        machine.host?.send { s in
            let v = u32(s.object("evaluate", ["expression": e])["value"])
            Task { @MainActor in address = v & ~1 }
        }
    }
    /// What the video chip's showing.
    private func screen() {
        machine.host?.send { s in
            let v = s.object("hardware")["video"] as? JSON ?? [:]
            let n = v["planes"] as? Int ?? 4, bytes = v["bytes"] as? Int ?? 160, plain = n == 4 ? 40 : 80
            let (base, mono) = (u32(v["base"]), v["mono"] as? Bool == true)
            Task { @MainActor in
                (planes, across, down, gap, layout) = (n, plain, mono ? 400 : 200, max(0, bytes - plain * n), .words)
                address = base
                field = "$" + hexa(base)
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

    private func draw() async {
        let (a, h, n, own, words) = (across, down, planes, ownColours, layout == .words)
        let rows = (0..<h).map { y in (0..<n).map { place($0, y) } }
        let r = try? await machine.host?.answer { s -> CGImage? in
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
        if let i = r ?? nil { image = i }
    }
    private func copy() {
        guard let image else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: image, size: .zero)])
    }
}
