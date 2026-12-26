import STKit
import SwiftUI

/// What sort of thing a write to the video chips changes.
enum VideoKind: String, CaseIterable {
    case colour = "Colours", address = "Screen address", mode = "Resolution and rate", scroll = "Scrolling"
    init(_ a: UInt32) {
        switch a & 0xFFFF {
        case 0x8240..<0x8260: self = .colour
        case 0x820A, 0x820B, 0x8260, 0x8261: self = .mode
        case 0x820E, 0x820F, 0x8264, 0x8265: self = .scroll
        default: self = .address
        }
    }
    var colour: Color { switch self { case .colour: .yellow; case .address: .green; case .mode: .red; case .scroll: .cyan } }
}
/// Something written to them, and where the picture had got to.
struct VideoWrite: Identifiable, Sendable {
    var id: Int, line: Int, clock: Int, address: UInt32, name: String, value: Int, colour: Int?, pc: UInt32, place: String
    init(_ i: Int, _ w: JSON) {
        (id, line, clock) = (i, w["line"] as? Int ?? 0, w["clock"] as? Int ?? 0)
        (address, name, value, colour) = (u32(w["address"]), w["name"] as? String ?? "", w["value"] as? Int ?? 0, w["colour"] as? Int)
        (pc, place) = (u32(w["pc"]), w["place"] as? String ?? "")
    }
    var kind: VideoKind { VideoKind(address) }
}

/// The chips and the system: the frame and what was changed on its way down,
/// the interrupts, the sound, every register, and what TOS is up to.
struct ChipsWindow: View {
    enum Tab: String, CaseIterable, Identifiable { case raster = "Raster", video = "Changes", interrupts = "Interrupts", sound = "Sound", registers = "Registers", system = "System"; var id: Self { self } }
    @State private var machine = Machine.shared
    @State private var tab: Tab
    init(tab: Tab = .raster) { _tab = State(initialValue: tab) }
    private var d: DebuggerModel { machine.debugger }

    var body: some View {
        Group {
            switch tab {
            case .raster: RasterView(d: d)
            case .video: ChangesView(d: d)
            case .interrupts: InterruptsView(d: d)
            case .sound: SoundView(d: d)
            case .registers: CustomRegistersView(d: d)
            case .system: SystemView(d: d)
            }
        }
        .frame(minWidth: 760, maxWidth: .infinity, minHeight: 480, maxHeight: .infinity)
        .navigationTitle("Chips & System")
        .navigationSubtitle(machine.isOn ? machine.paused ? "Paused" : "Running" : "The ST’s off")
        .toolbar { ToolbarItem(placement: .principal) { Picker("Show", selection: $tab) { ForEach(Tab.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented) } }
        .onAppear { d.watchers += 1; d.wantsHardware += 1; d.refresh() }
        .onDisappear { d.watchers -= 1; d.wantsHardware -= 1 }
        .disabled(!machine.isOn)
    }
}

/// Asks for something again and again, while it's looked at.
private struct Polling<T: Sendable>: ViewModifier {
    let every: Duration
    let ask: @Sendable (ST) throws -> T
    let take: (T) -> Void
    func body(content: Content) -> some View {
        content.task {
            while !Task.isCancelled {
                if let v = try? await Machine.shared.host?.answer(ask) { take(v) }
                try? await Task.sleep(for: every)
            }
        }
    }
}
private extension View {
    func polling<T: Sendable>(_ every: Duration, _ ask: @escaping @Sendable (ST) throws -> T, _ take: @escaping (T) -> Void) -> some View { modifier(Polling(every: every, ask: ask, take: take)) }
}

/// The last frame, borders, blanking and all, with a dot wherever a register was written.
private struct RasterView: View {
    let d: DebuggerModel
    struct Shot: Sendable { var image: CGImage?, lines: Int, clocks: Int, hertz: Int, inside: STKit.Picture.Area, width: Int, writes: [VideoWrite], total: Int, hidden: Int }
    @State private var shot: Shot?
    @State private var dots = 1.0
    @State private var at: (line: Int, clock: Int)?
    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                GeometryReader { g in
                    ZStack(alignment: .topLeading) {
                        if let i = shot?.image { Image(decorative: i, scale: 1).resizable() }
                        if let s = shot {
                            Canvas { c, size in
                                let x = size.width / Double(max(1, s.clocks)), y = size.height / Double(max(1, s.lines))
                                for w in s.writes { c.fill(Path(ellipseIn: CGRect(x: Double(w.clock) * x - 2.5, y: (Double(w.line) + 0.5) * y - 2.5, width: 5, height: 5)), with: .color(w.kind.colour)) }
                                let i = s.inside, k = size.width / Double(max(1, s.width))
                                c.stroke(Path(CGRect(x: i.x * k, y: i.y * y, width: i.width * k, height: i.height * y)), with: .color(.white.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            }.opacity(dots)
                        }
                    }
                    .onContinuousHover { p in
                        if case .active(let q) = p, let s = shot { at = (Int(q.y / g.size.height * Double(s.lines)), Int(q.x / g.size.width * Double(s.clocks))) } else { at = nil }
                    }
                }.background(.black)
                HStack {
                    Text(where_).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                    Spacer()
                    Slider(value: $dots, in: 0...1) { Text("Dots") }.frame(width: 200)
                }.padding(10)
            }.frame(minWidth: 460, maxWidth: .infinity)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ChipGroup("Written This Frame") {
                        ForEach(VideoKind.allCases, id: \.self) { k in
                            HStack { Label { Text(k.rawValue) } icon: { Circle().fill(k.colour).frame(width: 10, height: 10) }; Spacer(); Text("\(shot?.writes.filter { $0.kind == k }.count ?? 0)").monospacedDigit().foregroundStyle(.secondary) }.font(.callout)
                        }
                        ChipRow("In all", "\(shot?.total ?? 0)")
                    }
                    ChipGroup("Bitplanes") {
                        Text("Hide any, to see what’s on each.").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 4) { ForEach(0..<4) { mask($0) } }
                    }
                    ChipGroup("The Frame") {
                        ChipRow("Lines", "\(shot?.lines ?? 0), of \(shot?.clocks ?? 0) clocks")
                        ChipRow("A second", "\(shot?.hertz ?? 0)")
                    }
                    Text("The dashes are where the picture is when a program leaves it alone. A colour changed part of the way down lasts from its dot on; and a red dot in just the right place opens the border.").font(.callout).foregroundStyle(.secondary)
                }.padding(16)
            }.frame(minWidth: 230, idealWidth: 250, maxWidth: 320)
        }
        .polling(.milliseconds(150), { a in
            let p = a.picture(), b = a.object("hardware")["beam"] as? JSON ?? [:], w = a.object("video_writes", ["max": 4000])
            return Shot(image: p.image, lines: p.rows, clocks: b["clocks"] as? Int ?? 512, hertz: b["hertz"] as? Int ?? 50, inside: p.inside, width: p.width,
                        writes: (w["writes"] as? [JSON] ?? []).enumerated().map { VideoWrite($0, $1) }, total: w["total"] as? Int ?? 0, hidden: a.object("options")["hiddenPlanes"] as? Int ?? 0)
        }) { shot = $0 }
    }
    private var where_: String {
        guard let at, let s = shot else { return "Line and clock" }
        let near = s.writes.filter { $0.line == at.line }.min { abs($0.clock - at.clock) < abs($1.clock - at.clock) }
        return "Line \(at.line), clock \(at.clock)" + (near.map { ": \($0.name) = $\(String($0.value, radix: 16, uppercase: true)) at \($0.clock)" } ?? "")
    }
    private func mask(_ bit: Int) -> some View {
        let hidden = shot?.hidden ?? 0, off = hidden >> bit & 1 != 0
        return Button { shot?.hidden ^= 1 << bit; d.run("options", ["hiddenPlanes": hidden ^ 1 << bit]) } label: {
            Text("\(bit + 1)").font(.caption.bold()).frame(width: 28, height: 20).background(off ? Color.primary.opacity(0.08) : Color.accentColor, in: RoundedRectangle(cornerRadius: 4)).foregroundStyle(off ? Color.secondary : .white)
        }.buttonStyle(.plain)
    }
}

/// Everything written to the video chips in the last frame, in order, and what wrote it.
private struct ChangesView: View {
    let d: DebuggerModel
    @State private var writes: [VideoWrite] = []
    @State private var total = 0
    @State private var held = false
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(total == 0 ? "Nothing was written in the last frame" : "\(total) in the last frame").foregroundStyle(.secondary)
                Spacer()
                Toggle("Hold This Frame", isOn: $held).toggleStyle(.button)
            }.padding(10)
            Table(writes) {
                TableColumn("Line") { w in Text("\(w.line)").monospacedDigit() }.width(44)
                TableColumn("Clock") { w in Text("\(w.clock)").monospacedDigit() }.width(44)
                TableColumn("Register") { w in Label { Text(w.name) } icon: { Circle().fill(w.kind.colour).frame(width: 8, height: 8) } }.width(min: 110, ideal: 150)
                TableColumn("Value") { w in
                    HStack(spacing: 6) {
                        Text("$" + String(w.value, radix: 16, uppercase: true)).monospaced()
                        if let c = w.colour { RoundedRectangle(cornerRadius: 3).fill(MacST.colour(c)).frame(width: 26, height: 12) }
                    }
                }.width(min: 80, ideal: 100)
                TableColumn("By") { w in Button(w.place.isEmpty ? "$\(hexa(w.pc))" : w.place) { d.show(w.pc); Windows.open(.debugger) }.buttonStyle(.link).monospaced().help("Show it in the debugger") }
            }
        }
        .polling(.milliseconds(400), { a -> ([VideoWrite], Int) in
            let w = a.object("video_writes", ["max": 2000])
            return ((w["writes"] as? [JSON] ?? []).enumerated().map { VideoWrite($0, $1) }, w["total"] as? Int ?? 0)
        }) { if !held { (writes, total) = $0 } }
    }
}

/// The MFP: sixteen things that can interrupt, and its timers.
private struct InterruptsView: View {
    let d: DebuggerModel
    struct Row: Identifiable { var id: Int, name: String, vector: Int, address: UInt32, enabled: Bool, unmasked: Bool, pending: Bool, serving: Bool }
    var body: some View {
        let _ = d.hardwareNumber
        let rows = (d.hardware["interrupts"] as? [JSON] ?? []).map { r in
            let on = { (k: String) in r[k] as? Bool == true }
            return Row(id: r["number"] as? Int ?? 0, name: r["name"] as? String ?? "", vector: r["vector"] as? Int ?? 0, address: u32(r["address"]), enabled: on("enabled"), unmasked: on("unmasked"), pending: on("pending"), serving: on("serving"))
        }
        VStack(alignment: .leading, spacing: 0) {
            Table(rows) {
                TableColumn("") { r in Text("\(r.id)").monospacedDigit().foregroundStyle(.secondary) }.width(24)
                TableColumn("Interrupt") { r in Text(r.name.prefix(1).uppercased() + r.name.dropFirst()).foregroundStyle(r.enabled ? .primary : .secondary) }
                TableColumn("Enabled") { light($0.enabled, .green) }.width(60)
                TableColumn("Let through") { light($0.unmasked, .green) }.width(80)
                TableColumn("Pending") { light($0.pending, .orange) }.width(60)
                TableColumn("Being served") { light($0.serving, .blue) }.width(90)
                TableColumn("Goes to") { r in Button("$\(hexa(r.address))") { d.show(r.address); Windows.open(.debugger) }.buttonStyle(.link).monospaced() }.width(90)
            }
            .contextMenu(forSelectionType: Int.self) { ids in
                if let r = rows.first(where: { ids.contains($0.id) }) { Button("Stop When It Happens") { d.run("add_breakpoint", ["kind": "exception", "address": r.vector]) } }
            }
            Divider()
            ChipGroup("Timers") { TimerRows(timers: d.hardware["timers"] as? [JSON] ?? []) }.padding(16).frame(maxWidth: 460)
        }
    }
    private func light(_ on: Bool, _ c: Color) -> some View { Circle().fill(on ? c : Color.secondary.opacity(0.15)).frame(width: 9, height: 9).accessibilityLabel(on ? "yes" : "no") }
}

private struct SoundView: View {
    let d: DebuggerModel
    @State private var scope: [Int8] = []
    var body: some View {
        let _ = d.hardwareNumber
        let sound = d.hardware["sound"] as? JSON ?? [:], dma = d.hardware["dmaSound"] as? JSON ?? [:], voices = sound["voices"] as? [JSON] ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top, spacing: 30) {
                    ChipGroup("Voices") { SoundChannels(d: d, hardware: d.hardware) }.frame(maxWidth: 420)
                    ChipGroup("Shared") {
                        ChipRow("Noise", "\(Int(sound["noiseHertz"] as? Double ?? 0)) Hz")
                        ChipRow("Envelope", "shape \(sound["shape"] ?? 0), \((sound["envelopeHertz"] as? Double ?? 0).formatted(.number.precision(.fractionLength(0...1)))) Hz")
                    }.frame(maxWidth: 260)
                }
                ForEach(Array(voices.enumerated()), id: \.offset) { n, v in
                    trace(n, "Voice \(["A", "B", "C"][min(n, 2)]): period \(v["period"] ?? 0), \(v["envelope"] as? Bool == true ? "following the envelope" : "volume \(v["volume"] ?? 0)")")
                }
                if dma["present"] as? Bool == true {
                    trace(3, "Samples: $\(hexa(u32(dma["start"]))) to $\(hexa(u32(dma["end"]))), \(Int(dma["hertz"] as? Double ?? 0)) Hz, \(dma["stereo"] as? Bool == true ? "stereo" : "mono")\(dma["repeating"] as? Bool == true ? ", over and over" : "")")
                }
            }.padding(16)
        }
        .polling(.milliseconds(40), { $0.scope() }) { scope = $0 }
    }
    private func trace(_ n: Int, _ title: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.callout).monospacedDigit()
            Canvas { g, size in
                guard scope.count == 4 * ST.scopeLength else { return }
                var p = Path()
                let s = scope[(n * ST.scopeLength)..<((n + 1) * ST.scopeLength)]
                for (i, y) in s.enumerated() {
                    let q = CGPoint(x: Double(i) / Double(ST.scopeLength) * size.width, y: size.height / 2 - Double(y) / 128 * size.height / 2)
                    if i == 0 { p.move(to: q) } else { p.addLine(to: q) }
                }
                g.stroke(p, with: .color(.green), lineWidth: 1.2)
            }.frame(height: 84).background(Color(white: 0.08), in: RoundedRectangle(cornerRadius: 8))
        }
    }
}

private struct CustomRegistersView: View {
    let d: DebuggerModel
    @State private var all: [DebuggerModel.Custom] = []
    @State private var changed: Set<UInt32> = []
    @State private var search = ""
    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 10)], alignment: .leading, spacing: 3) {
                ForEach(all.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }) { r in
                    HStack {
                        Text(String(format: "%04X", r.address & 0xFFFF)).foregroundStyle(.tertiary)
                        Text(r.name).foregroundStyle(.secondary)
                        Spacer(minLength: 4)
                        Text(String(format: r.size == 1 ? "%02X" : r.size == 4 ? "%08X" : "%04X", r.value)).foregroundStyle(changed.contains(r.address) ? .red : .primary)
                    }
                    .font(.system(size: 12, design: .monospaced))
                    .contextMenu { Button("Stop When It’s Written") { d.run("add_breakpoint", ["kind": "write", "address": r.address, "length": r.size]) } }
                }
            }.padding(16)
        }
        .searchable(text: $search, prompt: "Find a register")
        .polling(.milliseconds(300), { a in a.list("custom_registers").map { DebuggerModel.Custom(name: $0["name"] as? String ?? "", address: UInt32($0["address"] as? Int ?? 0), value: UInt32($0["value"] as? Int ?? 0), size: $0["size"] as? Int ?? 2) } }) { new in
            let was = Dictionary(all.map { ($0.address, $0.value) }, uniquingKeysWith: { a, _ in a })
            changed = Set(new.filter { was[$0.address] != nil && was[$0.address] != $0.value }.map(\.address))
            all = new
        }
    }
}

/// What TOS knows about: programs, memory, cookies, and the vectors that have been taken.
private struct SystemView: View {
    let d: DebuggerModel
    enum Part: String, CaseIterable, Identifiable { case programs = "Programs", memory = "Memory", cookies = "Cookies", vectors = "Vectors"; var id: Self { self } }
    struct Row: Identifiable, Sendable { var id: Int, address: UInt32, name: String, detail: String, more: String }
    @State private var part = Part.programs
    @State private var rows: [Row] = []
    @State private var about = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $part) { ForEach(Part.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Text(about).foregroundStyle(.secondary).lineLimit(1)
            }.padding(10)
            Table(rows) {
                TableColumn("Name", value: \.name)
                TableColumn("At") { r in Text("$\(hexa(r.address))").monospaced().foregroundStyle(.secondary) }.width(90)
                TableColumn("") { r in Text(r.detail) }
                TableColumn(" ") { r in Text(r.more).foregroundStyle(.secondary) }
            }
            .overlay { if rows.isEmpty { ContentUnavailableView("Nothing there", systemImage: "questionmark.folder", description: Text(part == .programs ? "No program’s running, or a game’s taken over the machine." : "There’s none, or a game’s taken over the machine.")) } }
        }
        .polling(.milliseconds(700), { [part] a -> ([Row], String) in
            let s = try a.command("system") as? JSON ?? [:]
            return (Self.rows(part, s), s.isEmpty ? "" : "\(s["name"] ?? "") · drives \(s["drives"] ?? "") · screen at $\(hexa(u32(s["screen"])))")
        }) { (rows, about) = $0 }
        .id(part)
    }
    nonisolated private static func rows(_ p: Part, _ s: JSON) -> [Row] {
        (s[p.rawValue.lowercased()] as? [JSON] ?? []).enumerated().map { i, r in
            switch p {
            case .programs:
                let k = { (n: String) in "\(n.dropLast(4)) \((r[n] as? Int ?? 0).formatted())" }
                return Row(id: i, address: u32(r["basePage"]), name: r["running"] as? Bool == true ? "Running" : "Its parent", detail: [k("textSize"), k("dataSize"), k("bssSize")].joined(separator: ", "), more: "\(r["command"] ?? "")")
            case .memory:
                let free = r["free"] as? Bool == true
                return Row(id: i, address: u32(r["from"]), name: free ? "Free" : "Taken", detail: "\((r["size"] as? Int ?? 0).formatted()) bytes", more: free ? "" : "by the program at $\(hexa(u32(r["owner"])))")
            case .cookies:
                return Row(id: i, address: u32(r["value"]), name: r["name"] as? String ?? "", detail: "\(r["value"] ?? 0)", more: "")
            case .vectors:
                return Row(id: i, address: u32(r["address"]), name: "\(r["name"] ?? "")", detail: "vector \(r["vector"] ?? 0)", more: "")
            }
        }
    }
}
