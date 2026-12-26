import STKit
import SwiftUI

/// Machine ▸ Configure Machine: the model, processor, memory, drives, ROM and
/// hard discs in one place.
///
/// It's chosen as a draft: fitting it restarts the ST, as switching off
/// and on would, so nothing changes until Restart.
struct ConfigureMachineWindow: View {
    enum Tab: String, CaseIterable { case model, processor, drives, rom, hardDiscs }
    @State private var machine = Machine.shared
    @State private var settings = AppSettings.shared
    @State private var draft: MachineSetup
    @State private var tab: Tab
    @State private var error: String?

    init(tab: Tab = .model, draft: MachineSetup? = nil) {
        _draft = State(initialValue: draft ?? Machine.shared.setup)
        _tab = State(initialValue: tab)
    }

    private var pending: Bool { draft != machine.setup }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 12)
            TabView(selection: $tab) {
                page { SetupModel(draft: $draft, fitted: machine.setup) }.tabItem { Text("Model") }.tag(Tab.model)
                page { SetupProcessor(draft: $draft, fitted: machine.setup) }.tabItem { Text("CPU & Memory") }.tag(Tab.processor)
                page { SetupDrives(draft: $draft) }.tabItem { Text("Monitor & Floppies") }.tag(Tab.drives)
                page { SetupROM(draft: $draft, fitted: machine.setup, error: $error) }.tabItem { Text("ROM") }.tag(Tab.rom)
                page { SetupHardDiscs(draft: $draft, fitted: machine.setup, error: $error) }.tabItem { Text("Hard Discs") }.tag(Tab.hardDiscs)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
        .frame(minWidth: 720, idealWidth: 780, maxWidth: 1200, minHeight: 500, idealHeight: 660, maxHeight: 950)
        .safeAreaInset(edge: .bottom, spacing: 0) { restartBar }
        .animation(.snappy(duration: 0.25), value: draft)
        .onChange(of: machine.setup) { draft = machine.setup }
        .navigationTitle("Configure Machine")
        .alert("Configure Machine", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
    }

    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView { content().padding(16).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(systemName: draft.info.symbol).font(.system(size: 32, weight: .light)).foregroundStyle(Color.accentColor).frame(width: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(draft.info.title).font(.title.weight(.semibold))
                Text([draft.summary, AppSettings.roms.rom(for: draft)?.name].compactMap(\.self).joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Menu("Configuration") {
                Button("Save to My Machines…") { MyMachines.shared.ask(machine.setup) }
                Button("My Machines") { Windows.open(.machines) }
                Divider()
                Button("As It Was Sold") { let h = draft.hardDiscs; draft = draft.info.asSold; draft.hardDiscs = h }.disabled(draft == draft.info.asSold)
            }.fixedSize()
        }
    }

    private var restartBar: some View {
        VStack(spacing: 0) {
            if pending {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.arrow.circlepath").font(.title2).foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(draft.model != machine.setup.model ? "Restart as the \(draft.info.title)" : "Restart to fit the changes").font(.headline)
                        Text(draft.model != machine.setup.model ? "A new machine, with nothing in its floppy drives." : "As switching off and on: what’s in memory is lost. Floppies stay in their drives.").font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Revert") { draft = machine.setup }.keyboardShortcut(.cancelAction)
                    Button(machine.isOn ? "Restart Machine" : "Fit") {
                        do { if draft.model != machine.setup.model { try machine.replace(with: draft) } else { try machine.fit(draft) } } catch { self.error = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20).padding(.vertical, 12)
                .background(.bar).overlay(alignment: .top) { Divider() }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: pending)
    }
}

extension STModel {
    var symbol: String { name.hasPrefix("mega") ? "desktopcomputer" : "keyboard" }
    var badges: [Badge] {
        [Badge(MachineSetup.size(asSold.memory), .secondary)] + (isSTE ? [Badge("STE", .purple)] : []) + (asSold.blitter ? [Badge("Blitter", .secondary)] : [])
    }
}

// MARK: - The pages

struct SetupModel: View {
    @Binding var draft: MachineSetup
    let fitted: MachineSetup
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(nil, detail: "Each model remembers its own processor, memory, drives, ROM and hard discs. For games the 1040STFM’s the one; for those that say STE, the 1040STE.")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(STModel.all) { m in
                    ChoiceCard(symbol: m.symbol, title: m.title, subtitle: "\(m.year)", detail: m.about, badges: m.badges, selected: draft.model == m.name, fitted: fitted.model == m.name) {
                        // A model brings back what was last fitted to it.
                        if m.name != draft.model { draft = AppSettings.shared.setup(for: m.name) }
                    }
                }
            }
        }
    }
}

struct SetupProcessor: View {
    @Binding var draft: MachineSetup
    let fitted: MachineSetup
    private struct CPU { let name: String, mhz: Double, about: String; var fpu = false }
    private static let accelerators = [CPU(name: "68000", mhz: 16, about: "An accelerator with a cache."), CPU(name: "68010", mhz: 8, about: "Dropped into the socket. Most of TOS doesn’t mind."),
                                       CPU(name: "68030", mhz: 40, about: "The PAK everyone wanted.", fpu: true), CPU(name: "68040", mhz: 40, about: "Quick, and hot.", fpu: true), CPU(name: "68060", mhz: 60, about: "The fastest there was.", fpu: true)]
    private var choices: [CPU] {
        let s = draft.info.asSold
        return [CPU(name: s.cpu, mhz: s.mhz, about: "As it came.", fpu: s.fpu)] + Self.accelerators.filter { !($0.name == s.cpu && $0.mhz == s.mhz) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Processor", detail: "Nearly every game counts on the 68000 at 8 MHz. GEM programs are glad of more, and EmuTOS is happy with any of these: Atari’s TOS isn’t, past the 68010.")
                grid(160) {
                    ForEach(Array(choices.enumerated()), id: \.offset) { i, c in
                        ChoiceCard(symbol: "cpu", title: c.name, subtitle: "\(c.mhz.formatted(.number.precision(.fractionLength(0...1)))) MHz", detail: c.about, badges: i == 0 ? [Badge("As sold", .secondary)] : [],
                                   selected: draft.cpu == c.name && draft.mhz == c.mhz, fitted: fitted.model == draft.model && fitted.cpu == c.name && fitted.mhz == c.mhz) {
                            (draft.cpu, draft.mhz, draft.fpu) = (c.name, c.mhz, c.fpu)
                        }
                    }
                }
                if draft.cpu == "68030" { Toggle("A 68882, for floating-point sums", isOn: $draft.fpu) }
            }
            memory("Memory", "Half a megabyte does for the first games, and one for nearly all the rest. Some demos and STE games want more.", [512, 1024, 2048, 2560, 4096], \.memory)
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Other Chips", detail: "What came with some models, and could be fitted to others.")
                Toggle(isOn: $draft.blitter) { Text("Blitter"); Text("Copies and combines blocks of memory by itself. The desktop uses it if it’s there.") }.disabled(draft.info.isSTE)
                Toggle(isOn: $draft.clock) { Text("Battery-backed clock"); Text("It’s set by your Mac’s.") }
            }
        }
    }
    private func grid(_ w: CGFloat, @ViewBuilder _ c: () -> some View) -> some View { LazyVGrid(columns: [GridItem(.adaptive(minimum: w), spacing: 12)], spacing: 12, content: c) }
    private func memory(_ title: String, _ about: String, _ sizes: [Int], _ k: WritableKeyPath<MachineSetup, Int>) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(title, detail: about)
            grid(96) {
                ForEach(sizes, id: \.self) { n in
                    ChoiceCard(symbol: n == 0 ? "circle.slash" : n >= 2048 ? "memorychip.fill" : "memorychip", title: n == 0 ? "None" : MachineSetup.size(n), subtitle: nil, detail: nil,
                               badges: draft.info.asSold[keyPath: k] == n ? [Badge("As sold", .secondary)] : [], selected: draft[keyPath: k] == n, fitted: fitted.model == draft.model && fitted[keyPath: k] == n) { draft[keyPath: k] = n }
                }
            }
        }
    }
}

struct SetupDrives: View {
    @Binding var draft: MachineSetup
    private enum Monitor: String, CaseIterable { case colour, colour60, mono }
    private var monitor: Binding<Monitor> {
        Binding(get: { draft.mono ? .mono : draft.ntsc ? .colour60 : .colour }, set: { draft.mono = $0 == .mono; draft.ntsc = $0 == .colour60 })
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Monitor", detail: "It was one or the other: the mono one only does high resolution, and the colour one can’t. Games want the colour one, and nearly everything serious the mono.")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 12)], spacing: 12) {
                    ChoiceCard(symbol: "tv", title: "Colour", subtitle: "50 pictures a second", detail: "320 by 200 in 16 colours, or 640 by 200 in 4.", badges: [], selected: monitor.wrappedValue == .colour, fitted: false) { monitor.wrappedValue = .colour }
                    ChoiceCard(symbol: "tv", title: "Colour, American", subtitle: "60 pictures a second", detail: "The same, with less of a border. European games may run fast.", badges: [], selected: monitor.wrappedValue == .colour60, fitted: false) { monitor.wrappedValue = .colour60 }
                    ChoiceCard(symbol: "display", title: "Mono", subtitle: "71 pictures a second", detail: "640 by 400 in black and paper white, and steady as a rock.", badges: [], selected: monitor.wrappedValue == .mono, fitted: false) { monitor.wrappedValue = .mono }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("Floppy Drives", detail: "With two, the second disc of a game goes in by itself.")
                ForEach(0..<2, id: \.self) { d in
                    HStack {
                        Label(Machine.drive(d), systemImage: "opticaldiscdrive").frame(width: 80, alignment: .leading)
                        Picker(Machine.drive(d), selection: $draft.floppies[d]) { Text("None").tag(0); Text("Double density, 720K").tag(1); Text("High density, 1.44 MB").tag(2) }
                            .pickerStyle(.segmented).labelsHidden().disabled(d > 0 && draft.floppies[d - 1] == 0)
                    }
                }
                .onChange(of: draft.floppies) { if draft.floppies[0] == 0 { draft.floppies[1] = 0 } }
            }
        }
    }
}

struct SetupROM: View {
    @Binding var draft: MachineSetup
    let fitted: MachineSetup
    @Binding var error: String?
    @State private var settings = AppSettings.shared

    var body: some View {
        let _ = settings.romsNumber
        let roms = AppSettings.roms, m = draft.info, best = roms.best(for: draft)
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(nil, detail: "The operating system’s heart. EmuTOS, a free one, comes with MacST and runs a great many games and demos. For the rest add your own TOS ROMs, dumped from your machines.")
                Button("Add ROMs…") { Windows.open(.roms) }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ChoiceCard(symbol: "wand.and.stars", title: "Automatic", subtitle: best.map { "Now: \($0.name)" }, detail: "The best there is for the \(m.title).", badges: [], selected: draft.rom.isEmpty, fitted: fitted.rom.isEmpty) { draft.rom = "" }
                ForEach(roms.all) { r in
                    ChoiceCard(symbol: r.isBuiltIn ? "gift" : "square.stack.3d.up", title: r.name, subtitle: r.isBuiltIn ? "Built in" : r.id, detail: r.suits(m) ? (r.isBuiltIn ? "For every model." : r.known ? "A copy that’s known to be good." : "Not one MacST has met, but it says it’s a TOS.") : "Made for other models than the \(m.title).",
                               badges: [Badge(r.isBuiltIn ? "Free" : "\(r.version >> 8).\(String(format: "%02X", r.version & 0xFF)) \(r.country)", .secondary), Badge("\(r.size / 1024)K", .secondary)], selected: draft.rom == r.id, fitted: fitted.rom == r.id) { draft.rom = r.id }
                        .opacity(r.suits(m) ? 1 : 0.6)
                        .contextMenu {
                            if !r.isBuiltIn {
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([r.url]) }
                                Button("Move to Trash", role: .destructive) {
                                    do { try roms.remove(r) } catch { self.error = error.localizedDescription }
                                    if draft.rom == r.id { draft.rom = "" }
                                    settings.romsNumber += 1
                                }
                            }
                        }
                }
            }
            Text("Drop ROM files, folders or archives here to add them.").font(.callout).foregroundStyle(.tertiary).padding(.top, 6)
        }
        .dropDestination(for: URL.self) { u, _ in Windows.open(.roms); Task { await ROMAdder.shared.add(u) }; return true }
    }
}

struct SetupHardDiscs: View {
    @Binding var draft: MachineSetup
    let fitted: MachineSetup
    @Binding var error: String?
    @State private var making = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(nil, detail: "Images of whole discs, or of single partitions. EmuTOS finds them by itself; Atari’s TOS needs a driver on the disc, as it always did. The first one that can be starts the machine, when there’s no floppy in.")
                Button("New…") { making = true }
                Button("Add…") { add() }
            }
            if draft.hardDiscs.isEmpty {
                ContentUnavailableView("No Hard Discs", systemImage: "internaldrive", description: Text("Make one, empty or with files from your Mac or an archive on it, or drop an image here.")).frame(maxWidth: .infinity).padding(.vertical, 40)
            }
            ForEach(Array(draft.hardDiscs.enumerated()), id: \.element.path) { i, h in
                HStack(spacing: 14) {
                    Image(systemName: "internaldrive").font(.title).foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(h.name).font(.headline)
                        Text(about(h)).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Read only", isOn: $draft.hardDiscs[i].readOnly).toggleStyle(.checkbox)
                    Button { draft.hardDiscs.swapAt(i, i - 1) } label: { Image(systemName: "arrow.up") }.disabled(i == 0).help("Earlier")
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: h.path)]) } label: { Image(systemName: "folder") }.help("Show in Finder")
                    Button { draft.hardDiscs.remove(at: i) } label: { Image(systemName: "eject") }.help("Take it out. The file stays where it is.")
                }
                .padding(14)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .dropDestination(for: URL.self) { u, _ in u.forEach(fit); return true }
        .sheet(isPresented: $making) { NewHardDiscSheet { fit($0) } }
    }
    private func about(_ h: MachineSetup.HardDisc) -> String {
        guard let d = (try? ST.command("image", ["path": h.path])) as? JSON else { return "It isn’t where it was: \(h.path)" }
        let parts = (d["partitions"] as? [JSON] ?? []).map { p in
            "\(p["name"] as? String ?? p["device"] as? String ?? "?") \(p["format"] as? String ?? ""), \(ByteCountFormatter.string(fromByteCount: Int64(p["free"] as? Int ?? 0), countStyle: .binary)) free"
        }
        return (["\(ByteCountFormatter.string(fromByteCount: Int64(d["bytes"] as? Int ?? 0), countStyle: .binary))"] + parts).joined(separator: " · ")
    }
    private func fit(_ u: URL) {
        do {
            guard let d = try ST.command("look", ["path": u.path]) as? JSON, d["kind"] as? String == "hardDisc" else { throw STError("“\(u.lastPathComponent)” isn’t a hard disc image.") }
            guard !draft.hardDiscs.contains(where: { $0.path == u.path }) else { return }
            draft.hardDiscs.append(MachineSetup.HardDisc(path: u.path, readOnly: !FileManager.default.isWritableFile(atPath: u.path)))
        } catch { self.error = error.localizedDescription }
    }
    private func add() {
        let p = NSOpenPanel()
        (p.allowsMultipleSelection, p.message, p.directoryURL) = (true, "Choose hard disc images", AppSettings.hardDiscFolder)
        if p.runModal() == .OK { p.urls.forEach(fit) }
    }
}

struct NewHardDiscSheet: View {
    let done: (URL) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = "Work"
    @State private var megabytes = 32
    @State private var files: [URL] = []
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Hard Disc").font(.title2.bold())
            Form {
                TextField("Name", text: $name)
                Picker("Size", selection: $megabytes) { ForEach([10, 20, 32, 64, 128, 256, 512], id: \.self) { Text("\($0) MB").tag($0) } }
                LabeledContent("Put on it") {
                    VStack(alignment: .trailing) {
                        ForEach(files, id: \.self) { u in Text(u.lastPathComponent).lineLimit(1) }
                        Button(files.isEmpty ? "Choose Files…" : "Choose Others…") {
                            let p = NSOpenPanel()
                            (p.allowsMultipleSelection, p.canChooseDirectories, p.message) = (true, true, "Files, folders, or ZIP and LHA archives to unpack onto it")
                            if p.runModal() == .OK { files = p.urls }
                        }
                    }
                }
            }.formStyle(.grouped)
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { create() }.keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || working)
            }
        }
        .padding(20).frame(width: 460)
    }
    private func create() {
        let plain = name.replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
        var u = AppSettings.hardDiscFolder.appendingPathComponent("\(plain).hd"), n = 2
        while FileManager.default.fileExists(atPath: u.path) { u = AppSettings.hardDiscFolder.appendingPathComponent("\(plain) \(n).hd"); n += 1 }
        let a: [String: Any] = ["path": u.path, "label": plain, "megabytes": megabytes, "files": files.map(\.path)]
        working = true
        Task {
            let box = Box(a)
            let r = await Task.detached { () -> String? in do { try ST.command("new_hard_disc", box.value); return nil } catch { return error.localizedDescription } }.value
            working = false
            if let r { error = r } else { done(u); dismiss() }
        }
    }
}

// MARK: - Pieces

struct Badge: Hashable {
    let text: String, colour: Color
    init(_ t: String, _ c: Color) { (text, colour) = (t, c) }
}

struct SectionTitle: View {
    let title: String?, detail: String
    init(_ title: String?, detail: String) { (self.title, self.detail) = (title, detail) }
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title { Text(title).font(.title3.weight(.semibold)) }
            Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

/// Something that can be fitted.
struct ChoiceCard: View {
    let symbol: String, title: String, subtitle: String?, detail: String?, badges: [Badge], selected: Bool, fitted: Bool
    let action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Image(systemName: symbol).foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(title).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    if fitted, subtitle == nil, detail == nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Fitted").accessibilityLabel("Fitted") } else if fitted { Text("Fitted").font(.caption2.weight(.semibold)).fixedSize().padding(.horizontal, 6).padding(.vertical, 2).background(.green.opacity(0.2), in: Capsule()).foregroundStyle(.green) }
                }
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                if let detail { Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading) }
                if !badges.isEmpty {
                    Spacer(minLength: 0)
                    HStack(spacing: 4) { ForEach(badges, id: \.self) { b in Text(b.text).font(.caption2.weight(.medium)).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 2).background(b.colour.opacity(0.15), in: Capsule()).foregroundStyle(b.colour) } }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(selected ? AnyShapeStyle(Color.accentColor.opacity(0.1)) : AnyShapeStyle(.quaternary.opacity(hovering ? 0.8 : 0.45)), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2) }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
