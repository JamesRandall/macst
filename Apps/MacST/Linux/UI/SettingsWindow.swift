import STKit
import CGtk
import Foundation

@MainActor
enum SettingsWindow {
    private static var s: AppSettings { .shared }
    private static var m: Machine { .shared }
    private(set) static var open: Dialog?
    private(set) static var pages: ViewStack?

    static func show(_ page: String? = nil) {
        if open == nil {
            let all = ViewStack().add(general(), name: "general", title: "General", icon: "preferences-system-symbolic").add(picture(), name: "picture", title: "Picture & Sound", icon: "video-display-symbolic")
                .add(keyboard(), name: "keyboard", title: "Keyboard & Mouse", icon: "input-keyboard-symbolic").add(controllers(), name: "controllers", title: "Controllers", icon: "input-gaming-symbolic")
            let d = Dialog(title: "Preferences", content: ToolbarView(content: all).top(HeaderBar(title: all.switcher(narrow: true))), width: 800, height: 680)
            (open, pages) = (d, all)
            d.onClosed { (open, pages) = (nil, nil) }
            d.present(over: Ask.parent)
        }
        if let page { pages?.visible = page }
    }

    /// A switch for a setting, that follows it wherever it's changed.
    static func toggle(_ title: String, _ about: String? = nil, _ path: ReferenceWritableKeyPath<AppSettings, Bool>, _ then: @escaping () -> Void = {}) -> SwitchRow {
        let r = SwitchRow(title, subtitle: about, isOn: s[keyPath: path]) { if s[keyPath: path] != $0 { s[keyPath: path] = $0; then() } }
        r.track { r.isOn = s[keyPath: path] }
        return r
    }
    static func pick<T: Equatable>(_ title: String, _ about: String? = nil, _ all: [(T, String)], _ path: ReferenceWritableKeyPath<AppSettings, T>, _ then: @escaping () -> Void = {}) -> ComboRow {
        let r = ComboRow(title, subtitle: about, items: all.map(\.1), selected: all.firstIndex { $0.0 == s[keyPath: path] } ?? 0) { if s[keyPath: path] != all[$0].0 { s[keyPath: path] = all[$0].0; then() } }
        linux_preferences_combo_row_full_labels(cast(r.widget))
        r.track { r.selected = all.firstIndex { $0.0 == s[keyPath: path] } ?? 0 }
        return r
    }
    /// So much of something, from none to all of it.
    private static func slide(_ title: String, _ about: String? = nil, _ path: ReferenceWritableKeyPath<AppSettings, Double>, in range: ClosedRange<Double> = 0...1, _ then: @escaping () -> Void = {}) -> ActionRow {
        ActionRow(title, subtitle: about).suffix(Scale(value: s[keyPath: path], range: range, step: 0.05) { s[keyPath: path] = $0; then() }.drawValue(false).size(width: 240).accessibleLabel(title))
    }

    private static func general() -> Widget {
        let all = LaunchScreen.allCases
        return PreferencesPage {
            PreferencesGroup {
                ComboRow("When \(App.name) opens, show", items: all.map(\.title), selected: all.firstIndex(of: LaunchScreen.preference) ?? 0) { AppSettings.store.set(all[$0].rawValue, forKey: LaunchScreen.key) }
                Updates.row()
            }
            PreferencesGroup(title: "Discs") {
                toggle("Hurry while loading", "Everything goes as fast as the computer can manage while a floppy’s turning. For the authentic wait, leave it off.", \.hurryLoading) { m.optionsChanged() }
                toggle("Fast floppies", "The disc turns quicker than it should. A few protected ones mind.", \.fastFloppies) { m.optionsChanged() }
                toggle("Never write to my disc files", "What’s saved goes to a copy, which is used from then on. Otherwise plain images are written to, as discs were.", \.keepOriginals)
            }
            PreferencesGroup(title: "Running") {
                toggle("Rewind", "Keeps the last minute, to go back to and for the debugger’s backwards steps.", \.rewindEnabled) { m.optionsChanged() }
                toggle("Pause when \(App.name)’s in the background", nil, \.pauseInBackground)
            }
            PreferencesGroup(title: "AI Agents") {
                toggle("Let agents attach", "Programs on this computer, run by you, can work the ST with MCP. Changes when \(App.name) next opens.", \.servesAgents)
            }
            PreferencesGroup {
                ActionRow("Original discs, and copies", subtitle: "A copy’s kept of how each disc was before anything was saved to it.")
                    .suffix(Button("Show in Files") { _ = AppSettings.folder("Discs"); Platform.reveal(AppSettings.folder("Original Discs")) }.align(vertical: GTK_ALIGN_CENTER))
            }
        }
    }

    private static func picture() -> Widget {
        PreferencesPage {
            PreferencesGroup(title: "Picture") {
                pick("Style", nil, DisplayStyle.allCases.map { ($0, $0.name) }, \.displayStyle)
                pick("Size", "Filling the window follows whatever the program shows.", PictureSize.allCases.map { ($0, $0.name) }, \.pictureSize)
            }
            PreferencesGroup(title: "Sound") {
                slide("Volume", nil, \.volume) { m.applyVolume() }
                toggle("Mute", nil, \.muted) { m.applyVolume() }
                slide("Stereo", "How far apart an STE’s two sides are. An ST’s three voices are always in the middle.", \.separation) { m.optionsChanged() }
                pick("The filter on its way out", nil, SoundFilter.allCases.map { ($0, $0.name) }, \.filter) { m.optionsChanged() }
                toggle("Floppy drives’ noises", nil, \.driveNoises) { m.optionsChanged() }
            }
        }
    }

    private static func keyboard() -> Widget {
        let by = pick("Keys go by", "", KeyboardMode.allCases.map { ($0, $0.name) }, \.keyboardMode) { InputCenter.shared.releaseKeys() }
        // (On two lines, so that there's room for the choice.)
        by.track { by.subtitle = s.keyboardMode == .characters ? "Type as you always do:\nevery symbol comes out as it’s marked on your computer." : "For keymaps other than the American one the ST starts with,\nand games that care where keys are." }
        let mouse = pick("The mouse", "", MouseMode.allCases.map { ($0, $0.name) }, \.mouseMode) { InputCenter.shared.releaseKeys() }
        mouse.track { mouse.subtitle = s.mouseMode == .follow ? "Good for the desktop.\nGames that read the mouse themselves need it captured." : "Click the picture to give it to the ST; Alt+Ctrl+M gets it back." }
        return PreferencesPage {
            PreferencesGroup(description: "Alternate is the Alt on the right (AltGr): the one on the left is for \(App.name)’s own shortcuts. Help’s Page Up, and Undo’s Page Down or End.") { by }
            PreferencesGroup(title: "Mouse") { mouse; slide("Speed, when captured", nil, \.mouseSpeed, in: 0.25...3) }
            PreferencesGroup(title: "Joystick on the Keyboard", description: "Click a key to change it. Esc leaves it as it was.") {
                toggle("These keys are the joystick", "The joystick button along the top does this too.", \.keyboardJoystick) { InputCenter.shared.releaseKeys() }
                for k in JoystickKey.allCases { row(k) }
            }.headerSuffix(Button("Restore Defaults") { s.joystickKeys = JoystickKey.standard }.style("flat"))
        }
    }
    /// A key to change, by pressing another.
    private static func row(_ k: JoystickKey) -> Widget {
        let b = Button().align(vertical: GTK_ALIGN_CENTER).size(width: 130)
        var waiting = false
        func label() { b.label = waiting ? "Press a key…" : MacKey.name(s.joystickKeys[k.rawValue] ?? 0) }
        b.track { label() }
        b.onClicked { waiting = true; b.grabFocus(); label() }
        let keys = KeyController()
        keys.phase(GTK_PHASE_CAPTURE)
        keys.onPressed { _, code, _ in
            guard waiting, let c = PCKeys.macCode(code) else { return false }
            waiting = false
            if Int(c) != kVK_Escape { s.joystickKeys[k.rawValue] = c }
            label()
            return true
        }
        b.add(keys)
        let focus = FocusController()
        focus.onLeave { waiting = false; label() }
        b.add(focus)
        return ActionRow(k.name).suffix(b)
    }

    private static func controllers() -> Widget {
        let connected = ActionRow("Connected")
        connected.track { let n = InputCenter.shared.names; connected.subtitle = n.isEmpty ? "None" : n.joined(separator: ", ") }
        let does = [""] + Stick.named.map { "joy " + $0.name } + Keys.named.map(\.name)
        return PreferencesPage {
            PreferencesGroup(description: "Any controller that works with your computer works here. The first is in port 2, as games expect, with its buttons set up below. A second takes the mouse’s place in port 1 when it’s used.") {
                connected
                pick("Port 1, for the mouse", nil, PortDevice.allCases.map { ($0, $0.name) }, \.port1) { InputCenter.shared.replug() }
                pick("Port 2, for the joystick", nil, PortDevice.allCases.map { ($0, $0.name) }, \.port2) { InputCenter.shared.replug() }
                pick("The stick and D-pad are", nil, PadDirections.allCases.map { ($0, $0.name) }, \.padDirections)
            }
            PreferencesGroup(title: "Buttons") {
                for b in PadButton.allCases {
                    let now = { does.firstIndex(of: s.padButtons[b.rawValue] ?? "") ?? 0 }
                    let r = ComboRow(b.name, items: does.map(label), selected: now()) { if now() != $0 { s.padButtons[b.rawValue] = does[$0] } }
                    r.track { r.selected = now() }
                }
            }.headerSuffix(Button("Restore Defaults") { s.padButtons = PadButton.standard; s.padDirections = .joystick }.style("flat"))
        }
    }
    static func label(_ n: String) -> String {
        if n.isEmpty { return "Nothing" }
        if n.hasPrefix("joy ") { return "Joystick: " + String(n.dropFirst(4)) }
        return ["ENTER": "Enter (number pad)", "LSHIFT": "Left Shift", "RSHIFT": "Right Shift", "ALT": "Alternate", "CAPSLOCK": "Caps Lock", "HASH": "# (by Return)", "LESS": "< (by Shift)"][n] ?? (n.count > 1 ? n.capitalized : n)
    }
}
