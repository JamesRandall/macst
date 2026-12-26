import STKit
import SwiftUI

/// The ST's window: the monitor, and the toolbar.
struct ConsoleWindow: View {
    @State private var machine = Machine.shared

    var body: some View {
        ZStack {
            Color.black
            // (A new one each time it's switched on. SwiftUI keeps a closed window for the next time, but
            // closing it stops a Metal view's clock for good: the last picture would stay there.)
            ScreenView(machine: machine)
                .id(machine.timesOn)
                .opacity(machine.isOn ? 1 : 0)
                .accessibilityLabel("The ST’s screen")
            if machine.stopReason != nil || machine.paused { pausedBadge } else if machine.hurrying { hurryBadge }
            if let n = machine.notice {
                Text(n)
                    .font(.headline)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .glassEffect()
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 24)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: machine.notice)
        .frame(minWidth: 480, minHeight: 390)
        .navigationTitle(machine.title)
        .navigationSubtitle(subtitle)
        .toolbar(id: "console") { ConsoleToolbar(machine: machine) }
        .sheet(isPresented: $machine.showingTimeline) { RewindSheet(machine: machine) }
        .alert("MacST", isPresented: Binding(get: { machine.error != nil }, set: { if !$0 { machine.error = nil } })) { Button("OK") {} } message: { Text(machine.error ?? "") }
        .onAppear { machine.switchOn() }
        .onDisappear { machine.switchOff() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in machine.background(true) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in machine.background(false) }
    }

    private var subtitle: String {
        var s = machine.program == nil ? [] : [machine.setup.info.title]
        s.append(machine.setup.summary)
        if machine.mouseCaptured { s.append("⌃⌘M releases the mouse") } else if AppSettings.shared.keyboardJoystick { s.append("Joystick on the keyboard") }
        if machine.fullSpeed { s.append("\(machine.speed.formatted(.number.precision(.fractionLength(1))))× speed") }
        return s.joined(separator: " · ")
    }

    private var pausedBadge: some View {
        Button { machine.stopReason == nil ? machine.resume() : Windows.open(.debugger) } label: {
            Label(machine.stopReason ?? "Paused", systemImage: machine.stopReason == nil ? "pause.fill" : "ladybug.fill")
                .font(.callout.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive())
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(14)
    }

    private var hurryBadge: some View {
        Label(machine.lights.contains(.typing) ? "Typing" : machine.lights.contains(.starting) ? "Starting, \(Int(max(1, machine.speed)))× speed" : "Loading, \(Int(max(1, machine.speed)))× speed", systemImage: machine.lights.contains(.typing) ? "keyboard" : "opticaldisc")
            .font(.callout.weight(.semibold)).monospacedDigit()
            .padding(.horizontal, 14).padding(.vertical, 8)
            .glassEffect()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(14)
            .allowsHitTesting(false)
    }
}

struct ConsoleToolbar: CustomizableToolbarContent {
    let machine: Machine

    var body: some CustomizableToolbarContent {
        ToolbarItem(id: "library", placement: .navigation) {
            Button { Windows.open(.library) } label: { Label("Library", systemImage: "books.vertical") }.help("The Game Library")
        }
        ToolbarItem(id: "open") {
            Menu { MediaItems(machine: machine) } label: { Label("Open", systemImage: "opticaldisc") } primaryAction: { machine.openFile() }
                .help("Open a disc or program; hold for more")
        }
        ToolbarItem(id: "model") {
            Menu { ModelItems(machine: machine) } label: { Label(machine.setup.info.title, systemImage: machine.setup.info.symbol) } primaryAction: { Windows.open(.configure) }
                .help("Configure the machine; hold for the other models")
        }
        ToolbarItem(id: "reset") {
            Button { machine.reset() } label: { Label("Reset", systemImage: "arrow.counterclockwise") }.help("The button on the back: start again")
        }
        ToolbarItem(id: "power", showsByDefault: false) {
            Button { machine.powerCycle() } label: { Label("Power Cycle", systemImage: "power") }.help("Switch off and on again")
        }
        ToolbarItem(id: "rewind") {
            Menu {
                ForEach([1.0, 5, 30], id: \.self) { s in Button("Back \(Int(s)) Second\(s == 1 ? "" : "s")") { machine.rewind(s) } }
                Divider()
                Button("Timeline…") { machine.showingTimeline = true }
            } label: { Label("Rewind", systemImage: "backward.fill") } primaryAction: { machine.rewind(5) }
                .disabled(!AppSettings.shared.rewindEnabled)
                .help("Go back 5 seconds; hold for more")
        }
        ToolbarItem(id: "pause") {
            Button { machine.togglePause() } label: { Label(machine.paused ? "Resume" : "Pause", systemImage: machine.paused ? "play.fill" : "pause.fill") }
                .help(machine.paused ? "Resume" : "Pause")
        }
        ToolbarItem(id: "speed") {
            Toggle(isOn: Binding(get: { machine.fullSpeed }, set: { _ in machine.toggleSpeed() })) { Label("Full Speed", systemImage: "hare") }.help("Run as fast as possible")
        }
        ToolbarItem(id: "joystick") {
            Toggle(isOn: Binding(get: { AppSettings.shared.keyboardJoystick }, set: { machine.setKeyboardJoystick($0) })) { Label("Joystick", systemImage: "gamecontroller") }
                .help("Make the arrow keys and the space bar the joystick")
        }
        ToolbarItem(id: "mute", showsByDefault: false) {
            Toggle(isOn: Binding(get: { AppSettings.shared.muted }, set: { AppSettings.shared.muted = $0; machine.applyVolume() })) {
                Label("Mute", systemImage: AppSettings.shared.muted ? "speaker.slash" : "speaker.wave.2")
            }.help("Mute the sound")
        }
        ToolbarItem(id: "screenshot") {
            Button { machine.screenshot() } label: { Label("Screenshot", systemImage: "camera") }.help("Save a screenshot")
        }
        ToolbarItem(id: "record", showsByDefault: false) {
            Button { machine.toggleRecording() } label: {
                Label(machine.recording == nil ? "Record" : "Stop Recording", systemImage: machine.recording == nil ? "record.circle" : "stop.circle.fill")
                    .foregroundStyle(machine.recording == nil ? Color.primary : Color.red)
            }.help(machine.recording == nil ? "Record a movie" : "Stop recording")
        }
        ToolbarItem(id: "state") {
            Menu { StateItems(machine: machine) } label: { Label("Save State", systemImage: "square.and.arrow.down.on.square") } primaryAction: { machine.quickSave() }
                .help("Save where you are; hold for more")
        }
        ToolbarItem(id: "display", showsByDefault: false) {
            Menu { DisplayItems() } label: { Label("Display", systemImage: "tv") }.help("Display style")
        }
        ToolbarItem(id: "debugger", showsByDefault: false) {
            Button { Windows.open(.debugger) } label: { Label("Debugger", systemImage: "ladybug") }.help("Open the debugger")
        }
        ToolbarItem(id: "lights", placement: .primaryAction) {
            HStack(spacing: 10) {
                AgentLight()
                Light(label: "POWER", on: machine.isOn, colour: machine.lights.contains(.halted) ? .orange : .green).help("On, whatever it’s doing. (Orange if the processor’s given up.)")
                ForEach(Array(machine.floppies.enumerated()), id: \.offset) { d, f in
                    Button { Windows.open(.disc) } label: { Light(label: d == 0 ? "A" : "B", on: machine.lights.contains(.drive(d)), colour: machine.lights.contains(.writing) ? .orange : .green) }.help(f?.name ?? "\(Machine.drive(d)) is empty")
                }
                if !machine.setup.hardDiscs.isEmpty { Button { Windows.open(.disc) } label: { Light(label: "HD", on: machine.lights.contains(.hardDisc), colour: .green) }.help("The hard discs") }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
        }
    }
}

struct Light: View {
    let label: String, on: Bool, colour: Color
    var body: some View {
        VStack(spacing: 2) {
            Circle().fill(on ? colour : Color.secondary.opacity(0.25)).shadow(color: on ? colour.opacity(0.8) : .clear, radius: 3).frame(width: 7, height: 7)
            Text(label).font(.system(size: 8, weight: .medium)).foregroundStyle(.secondary)
        }
        .accessibilityElement()
        .accessibilityLabel("\(label) light \(on ? "on" : "off")")
    }
}

/// The discs that came with what's running, to swap between.
struct DiscSetItems: View {
    let machine: Machine
    var drive = 0
    var body: some View {
        let files = machine.otherDiscs
        if machine.discSet.count > 1 {
            ForEach(Array(machine.discSet.prefix(20).enumerated()), id: \.offset) { i, n in
                Toggle(n, isOn: Binding(get: { machine.floppies.indices.contains(drive) && machine.floppies[drive]?.name == n }, set: { _ in machine.swap(i, drive: drive) }))
                    .keyboardShortcut(drive == 0 && i < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option]) : nil)
            }
        } else if files.count > 1 {
            ForEach(Array(files.prefix(20).enumerated()), id: \.offset) { i, u in
                let n = u.deletingPathExtension().lastPathComponent
                Toggle(n, isOn: Binding(get: { machine.floppies.indices.contains(drive) && machine.floppies[drive]?.name == n }, set: { _ in machine.insert(u, drive: drive) }))
                    .keyboardShortcut(drive == 0 && i < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option]) : nil)
            }
        }
    }
}

struct MediaItems: View {
    let machine: Machine
    var body: some View {
        Button("Open…") { machine.openFile() }
        Divider()
        ForEach(Array(machine.floppies.enumerated()), id: \.offset) { d, f in
            Menu("\(Machine.drive(d)) \(f?.name ?? "Empty")") {
                DiscSetItems(machine: machine, drive: d)
                Button("Put In a Disc…") { machine.insertDisc(d) }
                Button("New Disc…") { machine.newDisc(d) }
                if let f {
                    Divider()
                    Toggle("Write-protected", isOn: Binding(get: { f.protected }, set: { machine.protect(d, $0) }))
                    Button("What’s On It") { Windows.open(.disc) }
                    if let u = f.file { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([u]) } }
                    Button("Eject") { machine.eject(d) }
                }
            }.disabled(!machine.isOn)
        }
        Divider()
        RecentItems(machine: machine)
    }
}

/// The models, each as it was last fitted out; and the user's own.
struct ModelItems: View {
    let machine: Machine
    var body: some View {
        ForEach(STModel.all) { m in
            Toggle(m.title, isOn: Binding(get: { machine.setup.model == m.name }, set: { _ in if machine.setup.model != m.name { machine.change(to: AppSettings.shared.setup(for: m.name)) } }))
        }
        if !MyMachines.shared.entries.isEmpty {
            Divider()
            ForEach(MyMachines.shared.entries) { e in Toggle(e.name, isOn: Binding(get: { machine.setup == e.setup }, set: { _ in machine.change(to: e.setup) })) }
        }
        Divider()
        Button("Configure Machine…") { Windows.open(.configure) }
        Button("ROMs…") { Windows.open(.roms) }
        Button("My Machines") { Windows.open(.machines) }
    }
}

struct RecentItems: View {
    let machine: Machine
    var body: some View {
        ForEach(AppSettings.shared.recent.prefix(10), id: \.self) { p in
            Button(GameLibrary.tidy(((p as NSString).lastPathComponent as NSString).deletingPathExtension)) { machine.open(URL(fileURLWithPath: p)) }
        }
    }
}

struct StateItems: View {
    let machine: Machine
    var body: some View {
        ForEach(1..<5) { i in Button("Save to Slot \(i)") { machine.quickSave(i) } }
        Divider()
        ForEach(1..<5) { i in
            let there = FileManager.default.fileExists(atPath: machine.quickURL(i).path)
            Button("Load Slot \(i)") { machine.quickLoad(i) }.disabled(!there)
        }
        Divider()
        Button("Save State As…") { machine.saveStateAs() }
        Button("Load State…") { machine.loadStateFrom() }
    }
}

struct DisplayItems: View {
    @State private var settings = AppSettings.shared
    var body: some View {
        Picker("Display", selection: $settings.displayStyle) { ForEach(DisplayStyle.allCases) { Text($0.name).tag($0) } }.pickerStyle(.inline)
        Picker("Picture", selection: $settings.pictureSize) { ForEach(PictureSize.allCases) { Text($0.name).tag($0) } }.pickerStyle(.inline)
    }
}

/// The last minute, as pictures to go back to.
struct RewindSheet: View {
    let machine: Machine
    @Environment(\.dismiss) private var dismiss
    @State private var shots: [(at: UInt64, image: CGImage)] = []
    @State private var now: UInt64 = 0
    @State private var hz = 1.0
    @State private var chosen = 0.0
    @State private var wasPaused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Rewind").font(.title2.bold())
            if shots.isEmpty {
                ContentUnavailableView("Nothing to go back to yet", systemImage: "backward.fill", description: Text("Play for a moment first."))
            } else {
                let i = min(Int(chosen), shots.count - 1)
                Image(decorative: shots[i].image, scale: 1).resizable().interpolation(.medium).aspectRatio(4.0 / 3, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 2) {
                    ForEach(Array(stride(from: 0, to: shots.count, by: max(1, shots.count / 12))), id: \.self) { n in
                        Image(decorative: shots[n].image, scale: 1).resizable().aspectRatio(4.0 / 3, contentMode: .fit)
                            .overlay { if abs(n - i) < max(1, shots.count / 12) / 2 + 1 { Rectangle().strokeBorder(.tint, lineWidth: 2) } }
                            .onTapGesture { chosen = Double(n) }
                    }
                }
                Slider(value: $chosen, in: 0...Double(max(1, shots.count - 1)), step: 1) { Text("When") }.labelsHidden()
                Text("\((Double(now - shots[i].at) / hz).formatted(.number.precision(.fractionLength(1)))) seconds ago").foregroundStyle(.secondary).monospacedDigit()
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { if !wasPaused { machine.resume() }; dismiss() }.keyboardShortcut(.cancelAction)
                Button("Go Back Here") {
                    let at = shots[min(Int(chosen), shots.count - 1)].at
                    machine.host?.send { _ = try? $0.command("go_to", ["at": at]) }
                    machine.resume()
                    dismiss()
                }.keyboardShortcut(.defaultAction).disabled(shots.isEmpty)
            }
        }
        .padding(22)
        .frame(width: 620)
        .task {
            wasPaused = machine.paused
            machine.pause()
            let size = ST.thumbnailSize
            guard let r = try? await machine.host?.answer({ s -> (UInt64, [(UInt64, [UInt32])], Double) in
                let n = (s.object("timeline")["snapshots"] as? [Any])?.count ?? 0
                return (s.now, (0..<n).map { let t = s.thumbnail($0); return (t.at, t.pixels) }, s.hz)
            }) else { return }
            (now, hz) = (r.0, r.2)
            shots = r.1.compactMap { s in CGImage.pixels(s.1, width: size.width, height: size.height).map { (s.0, $0) } }
            chosen = Double(max(0, shots.count - 1))
        }
    }
}
