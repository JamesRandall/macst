import STKit
import GameController
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { GeneralSettings() }
            Tab("Picture & Sound", systemImage: "tv") { PictureSettings() }
            Tab("Keyboard & Mouse", systemImage: "keyboard") { KeyboardSettings() }
            Tab("Controllers", systemImage: "gamecontroller") { ControllerSettings() }
        }
        .frame(width: 580)
    }
}

struct GeneralSettings: View {
    @State private var s = AppSettings.shared
    @AppStorage(LaunchScreen.key, store: AppSettings.store) private var launch = LaunchScreen.preference
    var body: some View {
        Form {
            Picker("When MacST opens, show", selection: $launch) { ForEach(LaunchScreen.allCases) { Text($0.title).tag($0) } }
            Section("Discs") {
                Toggle(isOn: $s.hurryLoading) { Text("Hurry while loading"); Text("Everything goes as fast as the Mac can manage while a floppy’s turning. For the authentic wait, leave it off.") }.onChange(of: s.hurryLoading) { Machine.shared.optionsChanged() }
                Toggle(isOn: $s.fastFloppies) { Text("Fast floppies"); Text("The disc turns quicker than it should. A few protected ones mind.") }.onChange(of: s.fastFloppies) { Machine.shared.optionsChanged() }
                Toggle(isOn: $s.keepOriginals) { Text("Never write to my disc files"); Text("What’s saved goes to a copy, which is used from then on. Otherwise plain images are written to, as discs were.") }
            }
            Section("Running") {
                Toggle(isOn: $s.rewindEnabled) { Text("Rewind"); Text("Keeps the last minute, to go back to and for the debugger’s backwards steps.") }.onChange(of: s.rewindEnabled) { Machine.shared.optionsChanged() }
                Toggle("Pause when MacST’s in the background", isOn: $s.pauseInBackground)
            }
            Section("AI Agents") {
                Toggle(isOn: $s.servesAgents) { Text("Let agents attach"); Text("Programs on this Mac, run by you, can work the ST with MCP. Changes when MacST next opens.") }
            }
            Section {
                LabeledContent { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([AppSettings.folder("Original Discs"), AppSettings.folder("Discs")]) } } label: { Text("Original discs, and copies"); Text("A copy’s kept of how each disc was before anything was saved to it.") }
            }
        }.formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
    }
}

struct PictureSettings: View {
    @State private var s = AppSettings.shared
    var body: some View {
        Form {
            Section("Picture") {
                Picker("Style", selection: $s.displayStyle) { ForEach(DisplayStyle.allCases) { Text($0.name).tag($0) } }.pickerStyle(.segmented)
                Picker(selection: $s.pictureSize) { ForEach(PictureSize.allCases) { Text($0.name).tag($0) } } label: { Text("Size"); Text("Filling the window follows whatever the program shows.") }
            }
            Section("Sound") {
                Slider(value: $s.volume, in: 0...1) { Text("Volume") } minimumValueLabel: { Image(systemName: "speaker") } maximumValueLabel: { Image(systemName: "speaker.wave.3") }
                    .onChange(of: s.volume) { Machine.shared.applyVolume() }
                Toggle("Mute", isOn: $s.muted).onChange(of: s.muted) { Machine.shared.applyVolume() }
                Slider(value: $s.separation, in: 0...1) { Text("Stereo"); Text("How far apart an STE’s two sides are. An ST’s three voices are always in the middle.") }.onChange(of: s.separation) { Machine.shared.optionsChanged() }
                Picker("The filter on its way out", selection: $s.filter) { ForEach(SoundFilter.allCases) { Text($0.name).tag($0) } }.onChange(of: s.filter) { Machine.shared.optionsChanged() }
                Toggle("Floppy drives’ noises", isOn: $s.driveNoises).onChange(of: s.driveNoises) { Machine.shared.optionsChanged() }
            }
        }.formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
    }
}

struct KeyboardSettings: View {
    @State private var s = AppSettings.shared
    @State private var waiting: JoystickKey?
    @State private var monitor: Any?
    var body: some View {
        Form {
            Section {
                Picker(selection: $s.keyboardMode) { ForEach(KeyboardMode.allCases) { Text($0.name).tag($0) } } label: { Text("Keys go by"); Text(s.keyboardMode == .characters ? "Type as you always do: every symbol comes out as it’s marked on your Mac." : "For keymaps other than the American one the ST starts with, and games that care where keys are.") }
                    .onChange(of: s.keyboardMode) { InputCenter.shared.releaseKeys() }
            } footer: { Text("Alternate is Option, and Delete is Forward Delete. Help’s Page Up, Undo’s Page Down or End, and Insert is Help.").foregroundStyle(.secondary) }
            Section("Mouse") {
                Picker(selection: $s.mouseMode) { ForEach(MouseMode.allCases) { Text($0.name).tag($0) } } label: { Text("The mouse"); Text(s.mouseMode == .follow ? "Good for the desktop. Games that read the mouse themselves need it captured." : "Click the picture to give it to the ST; Control-Command-M gets it back.") }.onChange(of: s.mouseMode) { InputCenter.shared.releaseKeys() }
                Slider(value: $s.mouseSpeed, in: 0.25...3) { Text("Speed, when captured") }
            }
            Section {
                Toggle(isOn: $s.keyboardJoystick) { Text("These keys are the joystick"); Text("The joystick button in the toolbar does this too.") }.onChange(of: s.keyboardJoystick) { InputCenter.shared.releaseKeys() }
                ForEach(JoystickKey.allCases) { k in
                    LabeledContent(k.name) { Button(waiting == k ? "Press a key…" : MacKey.name(s.joystickKeys[k.rawValue] ?? 0)) { wait(k) }.frame(minWidth: 90).foregroundStyle(waiting == k ? Color.accentColor : .primary) }
                }
            } header: { HStack { Text("Joystick on the Keyboard"); Spacer(); Button("Restore Defaults") { s.joystickKeys = JoystickKey.standard } } }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .onDisappear { stop() }
    }
    private func wait(_ k: JoystickKey) {
        stop()
        waiting = k
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { e in
            if e.type == .flagsChanged, !e.modifierFlags.contains(.option) { return e }
            if e.keyCode != 53 { s.joystickKeys[k.rawValue] = e.keyCode }
            stop()
            return nil
        }
    }
    private func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; waiting = nil }
}

struct ControllerSettings: View {
    @State private var s = AppSettings.shared
    @State private var connected: [String] = []
    var body: some View {
        Form {
            Section {
                LabeledContent("Connected", value: connected.isEmpty ? "None" : connected.joined(separator: ", "))
                Picker("Port 1, for the mouse", selection: $s.port1) { ForEach(PortDevice.allCases) { Text($0.name).tag($0) } }.onChange(of: s.port1) { InputCenter.shared.replug() }
                Picker("Port 2, for the joystick", selection: $s.port2) { ForEach(PortDevice.allCases) { Text($0.name).tag($0) } }.onChange(of: s.port2) { InputCenter.shared.replug() }
                Picker("The stick and D-pad are", selection: $s.padDirections) { ForEach(PadDirections.allCases) { Text($0.name).tag($0) } }
            } footer: { Text("Any controller that works with your Mac works here. The first is in port 2, as games expect, with its buttons set up below. A second takes the mouse’s place in port 1 when it’s used.").foregroundStyle(.secondary) }
            Section {
                ForEach(PadButton.allCases) { b in
                    Picker(b.name, selection: Binding(get: { s.padButtons[b.rawValue] ?? "" }, set: { s.padButtons[b.rawValue] = $0 })) {
                        Text("Nothing").tag("")
                        ForEach(Stick.named, id: \.name) { k in Text(Self.label("joy " + k.name)).tag("joy " + k.name) }
                        ForEach(Keys.named, id: \.name) { k in Text(Self.label(k.name)).tag(k.name) }
                    }
                }
            } header: { HStack { Text("Buttons"); Spacer(); Button("Restore Defaults") { s.padButtons = PadButton.standard; s.padDirections = .joystick } } }
        }
        .formStyle(.grouped).fixedSize(horizontal: false, vertical: true)
        .onAppear { list() }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidConnect)) { _ in list() }
        .onReceive(NotificationCenter.default.publisher(for: .GCControllerDidDisconnect)) { _ in list() }
    }
    static func label(_ n: String) -> String {
        if n.hasPrefix("joy ") { return "Joystick: " + String(n.dropFirst(4)) }
        return ["ENTER": "Enter (number pad)", "LSHIFT": "Left Shift", "RSHIFT": "Right Shift", "ALT": "Alternate", "CAPSLOCK": "Caps Lock", "HASH": "# (by Return)", "LESS": "< (by Shift)"][n] ?? (n.count > 1 ? n.capitalized : n)
    }
    private func list() { connected = GCController.controllers().map { $0.vendorName ?? "Controller" } }
}
