import AppKit
import Carbon.HIToolbox
import STKit
import GameController

extension PadButton {
    func isPressed(_ g: GCExtendedGamepad) -> Bool {
        switch self {
        case .a: g.buttonA.isPressed
        case .b: g.buttonB.isPressed
        case .x: g.buttonX.isPressed
        case .y: g.buttonY.isPressed
        case .leftShoulder: g.leftShoulder.isPressed
        case .rightShoulder: g.rightShoulder.isPressed
        case .leftTrigger: g.leftTrigger.isPressed
        case .rightTrigger: g.rightTrigger.isPressed
        case .menu: g.buttonMenu.isPressed
        case .options: g.buttonOptions?.isPressed == true
        }
    }
}

extension MacKey {
    static func name(_ code: UInt16) -> String {
        let named: [Int: String] = [
            kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_Return: "Return", kVK_Space: "Space", kVK_Tab: "Tab",
            kVK_Delete: "Delete", kVK_Escape: "Esc", kVK_Shift: "Shift", kVK_RightShift: "Right Shift", kVK_Control: "Control", kVK_Option: "Option",
            kVK_RightOption: "Right Option", kVK_ANSI_KeypadEnter: "Enter",
        ]
        if let n = named[Int(code)] { return n }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let p = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "Key \(code)" }
        let data = Unmanaged<CFData>.fromOpaque(p).takeUnretainedValue() as Data
        var dead: UInt32 = 0, n = 0, chars = [UniChar](repeating: 0, count: 4)
        data.withUnsafeBytes {
            _ = UCKeyTranslate($0.bindMemory(to: UCKeyboardLayout.self).baseAddress!, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                               OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &n, &chars)
        }
        let s = String(utf16CodeUnits: chars, count: n).uppercased()
        return s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Key \(code)" : s
    }
}

/// The keyboard, the mouse and the Mac's game controllers, as the ST's
/// keyboard and what's in its two ports.
@MainActor
final class InputCenter {
    static let shared = InputCenter()
    private struct Pressed { var code: UInt8?, stick: Stick = []; /// What Shift has to be, if it's not up to the user.
        var shift: Bool? }
    private var held: [UInt16: Pressed] = [:]
    private var order: [UInt16] = []
    private var modifiers: NSEvent.ModifierFlags = []
    private var tapped: Set<UInt8> = []
    private var buttons: Stick = []
    private weak var host: EmulatorHost?
    private(set) var controllers: [GCController] = []
    /// A second controller's taken the mouse's place in the first port.
    private var secondPad = false
    private var plugged: [PortDevice] = []
    /// What's down, for the tests.
    private(set) var pressed = Held()

    private let shift = Keys.code("LSHIFT")!, rightShift = Keys.code("RSHIFT")!, control = Keys.code("CTRL")!, caps = Keys.code("CAPSLOCK")!

    private init() {
        for n in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: .main) { _ in MainActor.assumeIsolated { InputCenter.shared.refresh() } }
        }
        refresh()
    }

    func attach(_ h: EmulatorHost?) { host = h; plugged = []; buttons = []; secondPad = false; update() }

    private func refresh() {
        controllers = GCController.controllers().filter { $0.extendedGamepad != nil }
        for c in controllers {
            c.extendedGamepad?.valueChangedHandler = { _, _ in MainActor.assumeIsolated { InputCenter.shared.update() } }
        }
        if controllers.count < 2 { secondPad = false }
        update()
    }

    /// What's in the ports: the settings, but for a second controller when it's being used.
    private var ports: [PortDevice] {
        let s = AppSettings.shared
        return [secondPad && s.port1 == .mouse ? .joystick : s.port1, s.port2]
    }
    /// It's a different machine: tell it again.
    func replug() { plugged = []; update() }

    /// What a key would press.
    private func translate(_ code: UInt16, _ characters: String?, _ plain: String?, _ m: NSEvent.ModifierFlags) -> Pressed? {
        let s = AppSettings.shared
        if s.keyboardJoystick, let j = JoystickKey.allCases.first(where: { s.joystickKeys[$0.rawValue] == code }) { return Pressed(stick: j.bit) }
        if let k = MacKey.same[code] { return Pressed(code: k) }
        if s.keyboardMode == .positions { return MacKey.positions[code].map { Pressed(code: $0) } }
        let british = Machine.shared.fittedROM?.isAmerican != true
        // With Control or Alternate it's the key that matters, not what it types.
        if !m.isDisjoint(with: [.control, .option, .command]) { return plain?.lowercased().first.flatMap { Keys.stroke($0, british: british) }.map { Pressed(code: $0.code) } ?? MacKey.positions[code].map { Pressed(code: $0) } }
        guard let c = characters?.first ?? plain?.first, let k = Keys.stroke(c, british: british) else { return MacKey.positions[code].map { Pressed(code: $0) } }
        // (The Mac's Caps Lock has done its work already, so it's the letter that says.)
        return Pressed(code: k.code, shift: k.shift)
    }

    @discardableResult
    func keyDown(_ code: UInt16, characters: String?, plain: String?, modifiers m: NSEvent.ModifierFlags = []) -> Bool {
        if held[code] != nil { return true }
        guard let h = translate(code, characters, plain, m) else { return false }
        held[code] = h
        order.append(code)
        update()
        return true
    }
    func keyUp(_ code: UInt16) {
        held[code] = nil
        order.removeAll { $0 == code }
        update()
    }
    func flags(_ code: UInt16, _ m: NSEvent.ModifierFlags) {
        let was = modifiers
        modifiers = m
        switch Int(code) {
        case kVK_Option, kVK_RightOption:
            if m.contains(.option) { keyDown(code, characters: nil, plain: nil) } else { keyUp(UInt16(kVK_Option)); keyUp(UInt16(kVK_RightOption)) }
        case kVK_CapsLock:
            // (The Mac's own Caps Lock does the work when characters are what matter.)
            if AppSettings.shared.keyboardMode == .positions, was.contains(.capsLock) != m.contains(.capsLock) { tap([caps]) }
        default:
            // Keys let go of while Command's down are never heard of again.
            if was.contains(.command), !m.contains(.command) { held.removeAll(); order.removeAll() }
        }
        update()
    }
    /// Presses some keys, for a moment.
    func tap(_ codes: Set<UInt8>, seconds: Double = 0.1) {
        tapped.formUnion(codes)
        update()
        Task { try? await Task.sleep(for: .seconds(seconds)); tapped.subtract(codes); update() }
    }
    func releaseKeys() { held.removeAll(); order.removeAll(); modifiers = []; buttons = []; update() }

    // MARK: The mouse

    func mouse(_ b: Stick, down: Bool) {
        secondPad = false
        if down { buttons.insert(b) } else { buttons.remove(b) }
        update()
    }
    func mouseMoved(dx: Double, dy: Double) {
        if secondPad { secondPad = false; update() }
        let k = AppSettings.shared.mouseSpeed
        host?.moveMouse(dx: dx * k, dy: dy * k)
    }
    func point(x: Double, y: Double) {
        if secondPad { secondPad = false; update() }
        host?.point(x: x, y: y)
    }

    func update() {
        var k = Held()
        k.keys = Set(held.values.compactMap(\.code)).union(tapped)
        // The last key typed has the say about Shift.
        let forced = order.reversed().lazy.compactMap { self.held[$0]?.shift }.first
        if forced ?? modifiers.contains(.shift) { k.keys.insert(modifiers.rawValue & 4 != 0 ? rightShift : shift) }
        if modifiers.contains(.control) { k.keys.insert(control) }
        // The first player's stick goes in the second port, as the mouse has the first.
        for h in held.values { k.ports[1].formUnion(h.stick) }
        for (i, c) in controllers.prefix(2).enumerated() {
            guard let g = c.extendedGamepad else { continue }
            let port = 1 - i, was = k.ports[port]
            read(g, player: i, &k)
            if i == 1, k.ports[port] != was { secondPad = true }
        }
        let p = ports
        if p[0] == .mouse { k.ports[0] = buttons }
        if p != plugged, let host {
            plugged = p
            host.send { _ = try? $0.command("ports", ["port1": p[0].rawValue, "port2": p[1].rawValue]) }
        }
        pressed = k
        host?.setInput(k)
    }

    private func read(_ g: GCExtendedGamepad, player: Int, _ k: inout Held) {
        let s = AppSettings.shared, stick = g.leftThumbstick, port = 1 - player
        let on = [g.dpad.up.isPressed || stick.yAxis.value > 0.5, g.dpad.down.isPressed || stick.yAxis.value < -0.5,
                  g.dpad.left.isPressed || stick.xAxis.value < -0.5, g.dpad.right.isPressed || stick.xAxis.value > 0.5]
        let cursors = player == 0 && s.padDirections == .cursors
        for (i, o) in on.enumerated() where o {
            if cursors, let c = Keys.code(["up", "down", "left", "right"][i]) { k.keys.insert(c) } else { k.ports[port].insert([.up, .down, .left, .right][i]) }
        }
        for b in PadButton.allCases where b.isPressed(g) {
            guard let n = s.padButtons[b.rawValue] else { continue }
            if n.hasPrefix("joy ") { if let j = Stick.named.first(where: { $0.name == n.dropFirst(4) }) { k.ports[port].insert(j.bit) } } else if let c = Keys.code(n) { k.keys.insert(c) }
        }
    }
}
