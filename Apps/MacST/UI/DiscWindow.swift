import STKit
import SwiftUI

/// What's on the floppies and hard discs: files to look at, copy out, and add.
struct DiscWindow: View {
    enum Source: Hashable { case floppy(Int), hard(Int, partition: Int), image(URL, partition: Int) }
    struct File: Identifiable, Hashable {
        var path: String, size: Int, isFolder: Bool, date: Date, flags: String
        var id: String { path }
        var name: String { String(path.split(separator: "/").last ?? "") }
        var within: String { path.split(separator: "/").dropLast().joined(separator: "/") }
    }
    @State private var machine = Machine.shared
    @State private var source = Source.floppy(0)
    @State private var images: [URL] = []
    @State private var all: [File] = []
    @State private var info: JSON = [:]
    @State private var within = ""
    @State private var selection: Set<String> = []
    @State private var error: String?
    @State private var reading: (name: String, text: String)?
    @State private var renaming: File?
    @State private var newFolder = false
    @State private var newName = ""

    private var files: [File] { all.filter { $0.within.caseInsensitiveCompare(within) == .orderedSame }.sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) } }
    private var chosen: [File] { all.filter { selection.contains($0.id) } }
    /// Hard discs can't be changed by two at once.
    private var canChange: Bool { if case .hard = source { false } else { info["free"] != nil && info["protected"] as? Bool != true } }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding(get: { source }, set: { if let s = $0 { source = s; within = ""; selection = [] } })) {
                Section("Floppies") {
                    ForEach(Array(machine.floppies.enumerated()), id: \.offset) { i, f in
                        Label { VStack(alignment: .leading) { Text(f?.name ?? "Empty").lineLimit(1); Text(Machine.drive(i)).font(.caption).foregroundStyle(.secondary) } } icon: { Image(systemName: f == nil ? "opticaldiscdrive" : "opticaldisc") }.tag(Source.floppy(i))
                    }
                }
                if !machine.setup.hardDiscs.isEmpty {
                    Section("Hard Discs") { ForEach(Array(machine.setup.hardDiscs.enumerated()), id: \.offset) { i, h in Label(h.name, systemImage: "internaldrive").tag(Source.hard(i, partition: 0)) } }
                }
                if !images.isEmpty { Section("Images") { ForEach(images, id: \.self) { u in Label(u.deletingPathExtension().lastPathComponent, systemImage: "doc").tag(Source.image(u, partition: 0)) } } }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 190)
            .safeAreaInset(edge: .bottom) { Button("Open an Image…") { openImage() }.padding(10) }
        } detail: { detail }
        .frame(minWidth: 720, minHeight: 400)
        .navigationTitle("Discs")
        .navigationSubtitle([info["name"] as? String, within.isEmpty ? nil : within].compactMap(\.self).joined(separator: ": "))
        .toolbar { toolbar }
        .sheet(isPresented: Binding(get: { reading != nil }, set: { if !$0 { reading = nil } })) { TextSheet(title: reading?.name ?? "", text: reading?.text ?? "") }
        .alert("Discs", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("OK") {} } message: { Text(error ?? "") }
        .alert(renaming == nil ? "New Folder" : "Rename", isPresented: Binding(get: { renaming != nil || newFolder }, set: { if !$0 { renaming = nil; newFolder = false } })) {
            TextField("Name", text: $newName)
            Button(renaming == nil ? "Create" : "Rename") {
                guard !newName.isEmpty else { return }
                if let f = renaming { ask("rename", ["file": f.path, "name": newName]) } else { ask("folder", ["file": within.isEmpty ? newName : "\(within)/\(newName)"]) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task(id: "\(machine.mediaNumber) \(source) \(machine.isOn)") { await load() }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) { Button { within = within.split(separator: "/").dropLast().joined(separator: "/") } label: { Label("Up", systemImage: "chevron.up") }.disabled(within.isEmpty).help("To the folder this one’s in") }
        ToolbarItemGroup {
            Button { newName = "FOLDER"; newFolder = true } label: { Label("New Folder", systemImage: "folder.badge.plus") }.disabled(!canChange).help("Make a folder")
            Button { addFiles() } label: { Label("Add Files…", systemImage: "square.and.arrow.down") }.disabled(!canChange).help("Copy files from the Mac")
            Button { extract(chosen) } label: { Label("Copy to the Mac…", systemImage: "square.and.arrow.up") }.disabled(chosen.isEmpty).help("Save copies of these")
            if case .floppy(let d) = source { Button { machine.eject(d) } label: { Label("Eject", systemImage: "eject") }.disabled(!has(d)).help("Take the disc out") }
        }
    }
    private func has(_ d: Int) -> Bool { machine.floppies.indices.contains(d) && machine.floppies[d] != nil }

    @ViewBuilder private var detail: some View {
        if case .floppy(let d) = source, !has(d) {
            ContentUnavailableView {
                Label("\(Machine.drive(d)) is empty", systemImage: "opticaldiscdrive")
            } description: { Text(machine.isOn ? "Drag a disc image here, or start with a new disc." : "Switch the ST on first.") } actions: {
                Button("Put In a Disc…") { machine.insertDisc(d) }
                Button("New Disc…") { machine.newDisc(d) }
            }.disabled(!machine.isOn).dropDestination(for: URL.self) { u, _ in _ = drop(u) }
        } else {
            VStack(spacing: 0) {
                Table(of: File.self, selection: $selection) {
                    TableColumn("Name") { f in Label(f.name, systemImage: f.isFolder ? "folder" : icon(f)) }.width(min: 150, ideal: 220)
                    TableColumn("Size") { f in Text(f.isFolder ? "" : f.size < 1024 ? "\(f.size)" : "\((f.size + 1023) / 1024)K").monospacedDigit().foregroundStyle(.secondary) }.width(54)
                    TableColumn("Changed") { f in Text(f.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary) }.width(min: 90, ideal: 140)
                    TableColumn("Attributes") { f in Text(f.flags).monospaced().foregroundStyle(.secondary) }.width(72)
                } rows: { ForEach(files) { f in TableRow(f).itemProvider { drag(f) } } }
                .contextMenu(forSelectionType: String.self) { ids in
                    let l = all.filter { ids.contains($0.id) }
                    if let f = l.first {
                        if l.count == 1 { Button(f.isFolder ? "Open" : "Read It") { read(f) } }
                        Button("Copy to the Mac…") { extract(l) }
                        if canChange {
                            Divider()
                            if l.count == 1 { Button("Rename…") { newName = f.name; renaming = f } }
                            Button("Delete", role: .destructive) { for f in l { ask("delete", ["file": f.path]) } }
                        }
                    }
                } primaryAction: { ids in if let f = all.first(where: { ids.contains($0.id) }) { read(f) } }
                .overlay { if files.isEmpty { ContentUnavailableView(info["free"] == nil ? "No files to show" : "Empty", systemImage: "doc", description: Text(info["free"] == nil ? info["why"] as? String ?? "This disc’s in a form of its own, as many games’ are." : canChange ? "Drag files here to put them on it." : "")) } }
                .dropDestination(for: URL.self) { u, _ in _ = drop(u) }
                Divider()
                HStack {
                    let parts = info["partitions"] as? [JSON] ?? []
                    if parts.count > 1 { Picker("Partition", selection: Binding(get: { partition }, set: { setPartition($0) })) { ForEach(Array(parts.enumerated()), id: \.offset) { i, p in Text(p["name"] as? String ?? p["device"] as? String ?? "\(i)").tag(i) } }.fixedSize() }
                    Text(summary).foregroundStyle(.secondary)
                    Spacer()
                    if case .floppy(let d) = source { Toggle("Write-protected", isOn: Binding(get: { info["protected"] as? Bool ?? false }, set: { machine.protect(d, $0) })) }
                    if case .hard = source { Text("In use by the ST, so it can only be read").foregroundStyle(.secondary) }
                }.font(.callout).padding(10)
            }
        }
    }
    private var summary: String {
        let size = { (k: String) in (info[k] as? Int).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .binary) } }
        return [info["format"] as? String, size("free").map { "\($0) free" }, size("capacity").map { "of \($0)" }].compactMap(\.self).joined(separator: " · ")
    }

    // MARK: Asking

    private var partition: Int { switch source { case .floppy: 0; case .hard(_, let p), .image(_, let p): p } }
    private func setPartition(_ p: Int) {
        switch source { case .floppy: break; case .hard(let n, _): source = .hard(n, partition: p); case .image(let u, _): source = .image(u, partition: p) }
        (within, selection) = ("", [])
    }
    /// Asks the right one of the core's commands.
    nonisolated private static func command(_ s: Source, _ a: JSON, _ st: ST?) throws -> JSON {
        let r: Any? = switch s {
        case .floppy(let d): try st?.command("disc", a.merging(["drive": d]) { x, _ in x })
        case .hard(let n, let p): try st?.command("hard_disc", a.merging(["number": n, "partition": p]) { x, _ in x })
        case .image(let u, let p): try ST.command("image", a.merging(["path": u.path, "partition": p]) { x, _ in x })
        }
        return r as? JSON ?? [:]
    }
    private func load() async {
        let s = source
        var v: JSON = [:]
        if case .image = s { do { v = try Self.command(s, [:], nil) } catch { self.error = error.localizedDescription } } else if let h = machine.host { v = (try? await h.answer { Box(try Self.command(s, [:], $0)) }.value) ?? [:] }
        guard s == source else { return }
        if let p = v["partitions"] as? [JSON] {
            v = (p.indices.contains(partition) ? p[partition] : [:]).merging(["partitions": p]) { x, _ in x }
        }
        info = v
        all = (v["files"] as? [JSON] ?? []).map {
            File(path: $0["path"] as? String ?? "", size: $0["size"] as? Int ?? 0, isFolder: $0["directory"] as? Bool ?? false, date: Date(timeIntervalSince1970: ($0["date"] as? Double ?? 0) - Double(TimeZone.current.secondsFromGMT())),
                 flags: $0["flags"] as? String ?? "")
        }
        selection = selection.filter { s in all.contains { $0.id == s } }
        if !within.isEmpty, !all.contains(where: { $0.isFolder && $0.path == within }) { within = "" }
    }
    @discardableResult
    private func ask(_ what: String, _ a: JSON = [:]) -> JSON? {
        let s = source, a = a.merging(["do": what]) { x, _ in x }
        do {
            let r: JSON
            if case .image = s { r = try Self.command(s, a, nil) } else { guard let h = machine.host else { return nil }; r = try h.ask { try Self.command(s, a, $0) } }
            if what != "extract" { machine.refreshMedia(); Task { await load() } }
            return r
        } catch { self.error = error.localizedDescription; return nil }
    }

    // MARK: Doing

    private func icon(_ f: File) -> String {
        let n = f.name.lowercased()
        if [".prg", ".app", ".tos", ".ttp", ".gtp", ".acc"].contains(where: n.hasSuffix) { return "app.dashed" }
        if [".txt", ".doc", ".asc", ".1st", ".me", ".s", ".asm", ".inf"].contains(where: n.hasSuffix) || n.hasPrefix("readme") { return "doc.text" }
        return "doc"
    }
    private func read(_ f: File) {
        if f.isFolder { within = f.path; selection = []; return }
        guard let t = ask("extract", ["file": f.path])?["text"] as? String else { return }
        let odd = t.prefix(2000).unicodeScalars.filter { $0.value < 32 && ![9, 10, 13, 27].contains($0.value) }.count
        guard odd < 4 else { return error = "“\(f.name)” isn’t text. Copy it to the Mac, or run it on the ST." }
        reading = (f.name, t)
    }
    private func extract(_ l: [File]) {
        if l.count == 1, !l[0].isFolder {
            let p = NSSavePanel()
            p.nameFieldStringValue = l[0].name
            if p.runModal() == .OK, let u = p.url { ask("extract", ["file": l[0].path, "to": u.path]) }
            return
        }
        let p = NSOpenPanel()
        (p.canChooseFiles, p.canChooseDirectories, p.canCreateDirectories, p.prompt, p.message) = (false, true, true, "Copy Here", "Choose where to copy them to")
        guard p.runModal() == .OK, let u = p.url else { return }
        for f in l { ask("extract", ["file": f.path, "to": u.appendingPathComponent(f.name).path]) }
    }
    private func drag(_ f: File) -> NSItemProvider? {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("MacST/\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let u = d.appendingPathComponent(f.name.replacingOccurrences(of: ":", with: "-"))
        return ask("extract", ["file": f.path, "to": u.path]) == nil ? nil : NSItemProvider(contentsOf: u)
    }
    private func addFiles() {
        let p = NSOpenPanel()
        (p.canChooseDirectories, p.allowsMultipleSelection) = (true, true)
        if p.runModal() == .OK { ask("add", ["from": p.urls.map(\.path), "within": within]) }
    }
    private func openImage() {
        let p = NSOpenPanel()
        (p.allowedContentTypes, p.message) = (Platform.types(Machine.discTypes + Machine.hardDiscTypes + ["img"]), "Choose a floppy or hard disc image to look into")
        guard p.runModal() == .OK, let u = p.url else { return }
        if !images.contains(u) { images.append(u) }
        source = .image(u, partition: 0)
    }
    private func drop(_ urls: [URL]) -> Bool {
        if case .floppy(let d) = source, let u = urls.first, Machine.discTypes.contains(u.pathExtension.lowercased()) { machine.insert(u, drive: d); return true }
        guard canChange else { return false }
        ask("add", ["from": urls.map(\.path), "within": within])
        return true
    }
}

struct TextSheet: View {
    let title: String, text: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.bold())
            ScrollView { Text(text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(8) }
                .background(Color(nsColor: .textBackgroundColor)).clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 640, height: 480)
    }
}
