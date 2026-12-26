import AppKit
import STKit
import SwiftUI
import UniformTypeIdentifiers

/// STs kept with names, to start again as they were: a folder for each,
/// with what it is (machine.json) and a picture of its screen.
@MainActor @Observable
final class MyMachines {
    static let shared = MyMachines()
    struct Entry: Identifiable, Equatable {
        let folder: URL
        var name: String, setup: MachineSetup, saved: Date
        var id: String { folder.lastPathComponent }
        var picture: NSImage? { NSImage(contentsOf: folder.appendingPathComponent("picture.png")) }
    }
    private struct File: Codable { var name: String, setup: MachineSetup, saved: Date }
    private(set) var entries: [Entry] = []
    @ObservationIgnored private let folder = AppSettings.folder("My Machines")

    init() { reload() }
    func reload() {
        let l = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
        entries = l.compactMap { u in Self.read(u.appendingPathComponent("machine.json")).map { Entry(folder: u, name: $0.name, setup: $0.setup, saved: $0.saved) } }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    private static func read(_ u: URL) -> File? { (try? Data(contentsOf: u)).flatMap { try? JSONDecoder().decode(File.self, from: $0) } }
    private func write(_ f: File, _ to: URL) throws {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try e.encode(f).write(to: to, options: .atomic)
    }

    @discardableResult
    func add(_ name: String, _ setup: MachineSetup, picture: CGImage? = nil) throws -> String {
        let id = UUID().uuidString, u = folder.appendingPathComponent(id)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        try picture?.png?.write(to: u.appendingPathComponent("picture.png"))
        try write(File(name: name, setup: setup, saved: .now), u.appendingPathComponent("machine.json"))
        reload()
        return id
    }
    func rename(_ e: Entry, _ name: String) { attempt { try write(File(name: name, setup: e.setup, saved: e.saved), e.folder.appendingPathComponent("machine.json")) }; reload() }
    func remove(_ e: Entry) { attempt { try FileManager.default.trashItem(at: e.folder, resultingItemURL: nil) }; reload() }
    private func attempt(_ f: () throws -> Void) { do { try f() } catch { NSAlert(error: error).runModal() } }

    func start(_ e: Entry) {
        let m = Machine.shared
        Windows.open(.console)
        m.change(to: e.setup)
        Windows.dismiss?(id: Windows.ID.welcome.rawValue)
    }

    /// Asks for a name, and keeps it.
    func ask(_ s: MachineSetup) {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        (a.messageText, a.informativeText) = ("Save to My Machines", "\(s.info.title): \(s.summary)")
        f.stringValue = "My \(s.info.title)"
        a.accessoryView = f
        a.addButton(withTitle: "Save")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty else { return }
        attempt { try add(f.stringValue, s, picture: Machine.shared.setup == s ? Machine.shared.host?.published.picture.image() : nil) }
        Windows.open(.machines)
    }
    func export(_ e: Entry) {
        let p = NSSavePanel()
        (p.allowedContentTypes, p.nameFieldStringValue) = ([.json], "\(e.name).json")
        if p.runModal() == .OK, let u = p.url { attempt { try write(File(name: e.name, setup: e.setup, saved: e.saved), u) } }
    }
    func importFile() {
        let p = NSOpenPanel()
        (p.allowedContentTypes, p.message) = ([.json], "Choose a machine that MacST exported")
        guard p.runModal() == .OK, let u = p.url else { return }
        attempt {
            guard let f = Self.read(u) else { throw STError("“\(u.lastPathComponent)” isn’t a machine that MacST exported.") }
            try add(f.name, f.setup)
        }
    }
}

struct MyMachinesView: View {
    @State private var machines = MyMachines.shared
    @State private var selection: String?
    @State private var renaming: MyMachines.Entry?
    @State private var newName = ""
    @State private var creating = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("My Machines").font(.largeTitle.bold())
                        Text("STs kept as you set them up: the model, processor, memory, drives, ROM and hard discs. Double-click one to start it.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button { creating = true } label: { Label("Create Machine…", systemImage: "plus") }.controlSize(.large)
                    Button { machines.importFile() } label: { Label("Import…", systemImage: "square.and.arrow.down") }.controlSize(.large)
                    Button { if let e = machines.entries.first(where: { $0.id == selection }) { machines.start(e) } } label: { Label("Start", systemImage: "power") }
                        .buttonStyle(.borderedProminent).tint(.green).controlSize(.large).disabled(selection == nil).keyboardShortcut(.defaultAction)
                }
                if machines.entries.isEmpty {
                    ContentUnavailableView {
                        Label("No Machines Yet", systemImage: "desktopcomputer")
                    } description: { Text("Create one here, or set the ST up as you like it and choose Machine ▸ Save to My Machines…") } actions: { Button("Create Machine…") { creating = true }.buttonStyle(.borderedProminent) }
                        .padding(.top, 60).frame(maxWidth: .infinity)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 24)], alignment: .leading, spacing: 24) {
                    ForEach(machines.entries) { e in
                        tile(e).onTapGesture(count: 2) { machines.start(e) }.simultaneousGesture(TapGesture().onEnded { selection = e.id }).contextMenu {
                            Button("Start") { machines.start(e) }
                            Divider()
                            Button("Rename…") { newName = e.name; renaming = e }
                            Button("Duplicate") { _ = try? machines.add(e.name + " copy", e.setup) }
                            Button("Export…") { machines.export(e) }
                            Divider()
                            Button("Move to Trash", role: .destructive) { machines.remove(e) }
                        }
                    }
                }
            }.padding(28)
        }
        .frame(minWidth: 700, minHeight: 420)
        .onAppear { machines.reload() }
        .sheet(isPresented: $creating) { CreateMachineSheet { selection = $0 } }
        .alert("Rename Machine", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let e = renaming, !newName.isEmpty { machines.rename(e, newName) } }
            Button("Cancel", role: .cancel) {}
        }
    }
    private func tile(_ e: MyMachines.Entry) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear.aspectRatio(1.23, contentMode: .fit).overlay {
                if let p = e.picture { Image(nsImage: p).resizable().aspectRatio(contentMode: .fill) } else {
                    LinearGradient(colors: [.blue.opacity(0.5), .indigo.opacity(0.2)], startPoint: .top, endPoint: .bottom).overlay { Image(systemName: e.setup.info.symbol).font(.system(size: 54, weight: .thin)).foregroundStyle(.white.opacity(0.8)) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selection == e.id ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.12)), lineWidth: selection == e.id ? 3 : 1) }
            Text(e.name).font(.headline).lineLimit(1)
            Text("\(e.setup.info.title) · \(e.setup.summary)").font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }.contentShape(Rectangle())
    }
}

/// Configure Machine's pages, for one that isn't there yet.
struct CreateMachineSheet: View {
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft = MachineSetup()
    @State private var name = "My ST"
    @State private var tab = 0
    @State private var error: String?
    private let none = { var s = MachineSetup(); s.model = ""; return s }()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack { TextField("Name", text: $name).textFieldStyle(.roundedBorder).font(.title3); Text("\(draft.info.title) · \(draft.summary)").foregroundStyle(.secondary).lineLimit(1) }
            Picker("Page", selection: $tab) { ForEach(Array(["Model", "CPU & Memory", "Floppies & TV", "ROM", "Hard Discs"].enumerated()), id: \.offset) { Text($1).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                Group {
                    switch tab {
                    case 0: SetupModel(draft: $draft, fitted: none)
                    case 1: SetupProcessor(draft: $draft, fitted: none)
                    case 2: SetupDrives(draft: $draft)
                    case 3: SetupROM(draft: $draft, fitted: none, error: $error)
                    default: SetupHardDiscs(draft: $draft, fitted: none, error: $error)
                    }
                }.padding(8)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") { do { done(try MyMachines.shared.add(name, draft)); dismiss() } catch { self.error = error.localizedDescription } }.keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }.padding(20).frame(width: 760, height: 600)
    }
}
