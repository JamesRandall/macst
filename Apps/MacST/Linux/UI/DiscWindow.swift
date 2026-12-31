import STKit
import CGtk
import Foundation

/// What's on the floppies and hard discs: files to look at, copy out, and add.
@MainActor
enum DiscWindow {
    static func make() -> Window { DiscBrowser().window }
}

@MainActor
private final class DiscBrowser {
    enum Source: Hashable { case floppy(Int), hard(Int, partition: Int), image(URL, partition: Int) }
    struct File {
        var path: String, size: Int, isFolder: Bool, date: Date, flags: String
        var name: String { String(path.split(separator: "/").last ?? "") }
        var within: String { path.split(separator: "/").dropLast().joined(separator: "/") }
    }
    private var m: Machine { .shared }
    private var source = Source.floppy(0)
    private var images: [URL] = []
    private var all: [File] = [], files: [File] = []
    private var info: JSON = [:]
    private var within = ""
    private var sources: [Source] = []

    private(set) var window: Window!
    private let list = ListBox(selection: GTK_SELECTION_SINGLE).style("navigation-sidebar"), table = Table(selection: .multiple), title = WindowTitle("Discs")
    private let up = Button(icon: "go-up-symbolic").tooltip("To the folder this one’s in"), folder = Button(icon: "folder-new-symbolic").tooltip("Make a folder")
    private let addButton = MenuButton(icon: "list-add-symbolic").tooltip("Copy files from the computer"), copy = Button(icon: "document-send-symbolic").tooltip("Save copies of these"), ejects = Button(icon: "media-eject-symbolic").tooltip("Take the disc out")
    private let summary = Label("", style: "dim-label").xalign(0).ellipsize(), busy = Label("In use by the ST, so it can only be read", style: "dim-label")
    private let partitions: DropDown, protects: CheckButton, stack = Stack()
    private let none = StatusPage(icon: "media-floppy-symbolic", title: "", description: ""), nothing = StatusPage(icon: "text-x-generic-symbolic", title: "", description: "").compact()

    init() {
        weak var me: DiscBrowser?
        partitions = DropDown([]) { me?.setPartition($0) }
        protects = CheckButton("Write-protected") { on in
            guard let me, case .floppy(let d) = me.source, me.info["protected"] as? Bool != on else { return }
            me.m.protect(d, on)
        }
        let bar = HeaderBar(title: title).start(up).start(folder).start(addButton).start(copy).start(ejects)
        let side = Box(.vertical) { ScrolledWindow(list, horizontal: GTK_POLICY_NEVER).expand(); Button("Open an Image…") { me?.openImage() }.margin(10) }.size(width: 200)
        let put = Box(.horizontal, spacing: 8) {
            Button("Put In a Disc…") { if case .floppy(let d) = me?.source { Machine.shared.insertDisc(d) } }.style("pill")
            Button("New Disc…") { if case .floppy(let d) = me?.source { Machine.shared.newDisc(d) } }.style("pill")
        }.align(horizontal: GTK_ALIGN_CENTER)
        put.track { put.isEnabled = Machine.shared.isOn }
        stack.add(Box(.vertical) { none.expand(); put.margin(bottom: 60) }, name: "empty")
        stack.add(Box(.vertical) {
            Overlay(ScrolledWindow(table).expand()) { nothing.canTarget(false) }
            Separator()
            Box(.horizontal, spacing: 10) { partitions; summary.expand(horizontal: true); protects; busy }.margin(10)
        }, name: "files")
        window = toolWindow("Discs", 860, 520, header: bar, Paned(.horizontal, start: side, end: stack.expand(), position: 200).resizes(start: false, end: true).expand())
        window.minimumSize(width: 720, height: 400)
        window.keep(self)
        me = self

        table.column("Name", expand: true) { me?.files[$0].isFolder == true ? "📁 " + (me?.files[$0].name ?? "") : me?.files[$0].name ?? "" }
        table.column("Size", width: 80, alignRight: true) { i in guard let f = me?.files[i] else { return "" }; return f.isFolder ? "" : f.size < 1024 ? "\(f.size)" : "\((f.size + 1023) / 1024)K" }
        table.column("Changed", width: 170) { me?.files[$0].date.formatted(date: .abbreviated, time: .shortened) ?? "" }
        table.column("Attributes", width: 100, monospace: true) { me?.files[$0].flags ?? "" }
        table.onActivate { i in if let me { me.read(me.files[i]) } }
        table.onSelectionChanged { me?.copy.isEnabled = !$0.isEmpty }
        table.onContextClick { x, y in me?.menu(x, y) }
        table.add(DragSource { _, _ in me?.dragged() })
        stack.onDropFiles { u, _, _ in me?.drop(u) ?? false }
        list.onSelect { i in
            guard let me, let i, me.sources.indices.contains(i), !me.same(me.sources[i], me.source) else { return }
            (me.source, me.within) = (me.sources[i], "")
            me.load()
        }
        up.onClicked { if let me { me.within = me.within.split(separator: "/").dropLast().joined(separator: "/"); me.show() } }
        folder.onClicked { Ask.words("New Folder", nil, "FOLDER", "C_reate") { n in if let me, !n.isEmpty { me.ask("folder", ["file": me.within.isEmpty ? n : "\(me.within)/\(n)"]) } } }
        copy.onClicked { if let me { me.extract(me.chosen) } }
        ejects.onClicked { if let me, case .floppy(let d) = me.source { me.m.eject(d) } }
        // (GTK asks for files or for a folder, and not for either.)
        window.action("add-files") { Platform.chooseSeveral([], "Choose files to put on it") { me?.put($0) } }
        window.action("add-folder") { FileDialogs.chooseFolder(title: "Choose a folder to put on it") { if let u = $0 { me?.put([u]) } } }
        addButton.menu = Menu(entries: [MenuItem("Add Files…", "win.add-files"), MenuItem("Add a Folder…", "win.add-folder")])
        window.track { [unowned self] in
            _ = (m.mediaNumber, m.isOn, m.floppies, m.setup.hardDiscs)
            MainLoop.after(0) { me?.fill(); me?.load() }
        }
    }

    // MARK: Showing

    /// The same disc, whichever part of it.
    private func same(_ a: Source, _ b: Source) -> Bool {
        switch (a, b) {
        case (.floppy(let x), .floppy(let y)): x == y
        case (.hard(let x, _), .hard(let y, _)): x == y
        case (.image(let x, _), .image(let y, _)): x == y
        default: false
        }
    }
    private func fill() {
        var rows: [Widget] = []
        sources = []
        func row(_ s: Source, _ icon: String, _ name: String, _ about: String?) {
            sources.append(s)
            rows.append(Box(.horizontal, spacing: 10) {
                Icon(icon)
                Box(.vertical) { Label(name).xalign(0).ellipsize(); if let about { Label(about, style: "caption", "dim-label").xalign(0) } }.align(vertical: GTK_ALIGN_CENTER)
            }.margin(vertical: 6))
        }
        for (i, f) in m.floppies.enumerated() { row(.floppy(i), "media-floppy-symbolic", f?.name ?? "Empty", Machine.drive(i)) }
        for (i, h) in m.setup.hardDiscs.enumerated() { row(.hard(i, partition: 0), "drive-harddisk-symbolic", h.name, "Hard disc") }
        for u in images { row(.image(u, partition: 0), "text-x-generic-symbolic", u.deletingPathExtension().lastPathComponent, "Image") }
        let at = sources.firstIndex { same($0, source) }
        if at == nil { (source, within) = (.floppy(0), "") }
        list.set(rows)
        list.select(at ?? 0)
    }
    private func has(_ d: Int) -> Bool { m.floppies.indices.contains(d) && m.floppies[d] != nil }
    /// Hard discs can't be changed by two at once.
    private var canChange: Bool { if case .hard = source { false } else { info["free"] != nil && info["protected"] as? Bool != true } }
    private var chosen: [File] { table.selectedRows.sorted().compactMap { files.indices.contains($0) ? files[$0] : nil } }

    private func show() {
        files = all.filter { $0.within.caseInsensitiveCompare(within) == .orderedSame }.sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
        table.select([])
        table.reload(count: files.count)
        title.subtitle = [info["name"] as? String, within.isEmpty ? nil : within].compactMap { $0 }.joined(separator: ": ")
        up.isEnabled = !within.isEmpty
        folder.isEnabled = canChange
        addButton.isEnabled = canChange
        copy.isEnabled = false
        var floppy = false, hard = false, empty = false
        switch source {
        case .floppy(let d): (floppy, empty) = (true, !has(d)); none.title = "\(Machine.drive(d)) is empty"
        case .hard: hard = true
        case .image: break
        }
        none.detail = m.isOn ? "Drag a disc image here, or start with a new disc." : "Switch the ST on first."
        (ejects.isVisible, ejects.isEnabled, protects.isVisible, busy.isVisible) = (floppy, !empty, floppy, hard)
        protects.isOn = info["protected"] as? Bool ?? false
        stack.visible = empty ? "empty" : "files"
        nothing.isVisible = files.isEmpty
        nothing.title = info["free"] == nil ? "No files to show" : "Empty"
        nothing.detail = info["free"] == nil ? info["why"] as? String ?? "This disc’s in a form of its own, as many games’ are." : canChange ? "Drag files here to put them on it." : ""
        let parts = info["partitions"] as? [JSON] ?? []
        partitions.isVisible = parts.count > 1
        partitions.setItems(parts.enumerated().map { i, p in p["name"] as? String ?? p["device"] as? String ?? "\(i)" }, selected: partition)
        let size = { (k: String) in (self.info[k] as? Int).map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .binary) } }
        summary.text = [info["format"] as? String, size("free").map { "\($0) free" }, size("capacity").map { "of \($0)" }].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Asking

    private var partition: Int { switch source { case .floppy: 0; case .hard(_, let p), .image(_, let p): p } }
    private func setPartition(_ p: Int) {
        guard p != partition else { return }
        switch source { case .floppy: break; case .hard(let n, _): source = .hard(n, partition: p); case .image(let u, _): source = .image(u, partition: p) }
        within = ""
        load()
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
    private func load() {
        let s = source
        Task { @MainActor in
            var v: JSON = [:]
            if case .image = s { do { v = try Self.command(s, [:], nil) } catch { Ask.tell("Discs", error.localizedDescription) } } else if let h = m.host { v = (try? await h.answer { STKit.Box(try Self.command(s, [:], $0)) }.value) ?? [:] }
            guard s == source else { return }
            if let p = v["partitions"] as? [JSON] {
                v = (p.indices.contains(partition) ? p[partition] : [:]).merging(["partitions": p]) { x, _ in x }
            }
            info = v
            all = (v["files"] as? [JSON] ?? []).map {
                File(path: $0["path"] as? String ?? "", size: $0["size"] as? Int ?? 0, isFolder: $0["directory"] as? Bool ?? false, date: Date(timeIntervalSince1970: ($0["date"] as? Double ?? 0) - Double(TimeZone.current.secondsFromGMT())),
                     flags: $0["flags"] as? String ?? "")
            }
            if !within.isEmpty, !all.contains(where: { $0.isFolder && $0.path == within }) { within = "" }
            show()
        }
    }
    @discardableResult
    private func ask(_ what: String, _ a: JSON = [:]) -> JSON? {
        let s = source, a = a.merging(["do": what]) { x, _ in x }
        do {
            let r: JSON
            if case .image = s { r = try Self.command(s, a, nil) } else { guard let h = m.host else { return nil }; r = try h.ask { try Self.command(s, a, $0) } }
            if what != "extract" { m.refreshMedia(); load() }
            return r
        } catch { Ask.tell("Discs", error.localizedDescription); return nil }
    }

    // MARK: Doing

    private func menu(_ x: Double, _ y: Double) {
        let l = chosen
        guard let f = l.first else { return }
        var items: [(String, (@MainActor () -> Void)?)] = l.count == 1 ? [(f.isFolder ? "Open" : "Read It", { self.read(f) })] : []
        items.append(("Copy to the Computer…", { self.extract(l) }))
        if canChange {
            items.append(("", nil))
            if l.count == 1 { items.append(("Rename…", { Ask.words("Rename", nil, f.name, "_Rename") { n in if !n.isEmpty { self.ask("rename", ["file": f.path, "name": n]) } } })) }
            items.append(("Delete", { for f in l { self.ask("delete", ["file": f.path]) } }))
        }
        contextMenu(table, x, y, items)
    }
    private func read(_ f: File) {
        if f.isFolder { within = f.path; return show() }
        guard let t = ask("extract", ["file": f.path])?["text"] as? String else { return }
        let odd = t.prefix(2000).unicodeScalars.filter { $0.value < 32 && ![9, 10, 13, 27].contains($0.value) }.count
        guard odd < 4 else { return Ask.tell("Discs", "“\(f.name)” isn’t text. Copy it to the computer, or run it on the ST.") }
        let text = TextView(text: t.replacingOccurrences(of: "\r", with: ""), monospace: true).margins(10)
        let copies = Button("Copy") { Clipboard.setText(t) }
        Dialog(title: f.name, content: ToolbarView(content: ScrolledWindow(text).expand()).top(HeaderBar().start(copies)), width: 680, height: 500).present(over: window)
    }
    private func extract(_ l: [File]) {
        if l.count == 1, !l[0].isFolder { return Platform.save(as: l[0].name) { self.ask("extract", ["file": l[0].path, "to": $0.path]) } }
        FileDialogs.chooseFolder(title: "Choose where to copy them to") { u in
            guard let u else { return }
            for f in l { self.ask("extract", ["file": f.path, "to": u.appendingPathComponent(f.name).path]) }
        }
    }
    private func dragged() -> [URL]? {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("\(App.name)/\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return chosen.compactMap { f in
            let u = d.appendingPathComponent(f.name.replacingOccurrences(of: "/", with: "-"))
            return ask("extract", ["file": f.path, "to": u.path]) == nil ? nil : u
        }
    }
    private func put(_ u: [URL]) { ask("add", ["from": u.map(\.path), "within": within]) }
    private func openImage() {
        Platform.choose(Machine.discTypes + Machine.hardDiscTypes + ["img"], "Choose a floppy or hard disc image to look into") { [self] u in
            if !images.contains(u) { images.append(u) }
            (source, within) = (.image(u, partition: 0), "")
            fill()
            load()
        }
    }
    private func drop(_ urls: [URL]) -> Bool {
        if case .floppy(let d) = source, let u = urls.first, Machine.discTypes.contains(u.pathExtension.lowercased()) { m.insert(u, drive: d); return true }
        guard canChange else { return false }
        put(urls)
        return true
    }
}
