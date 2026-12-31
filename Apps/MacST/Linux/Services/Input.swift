import STKit
import CGtk
import CSDL3
import Foundation
import Observation

/// The keyboard, the mouse and the computer's game controllers (through
/// SDL), as the ST's keyboard and what's in its two ports.
@MainActor @Observable
final class InputCenter {
    static let shared = InputCenter()
    /// (Alt's the app's, on the left: the one on the right is the ST's Alternate.)
    struct Modifiers: OptionSet {
        let rawValue: Int
        static let shift = Modifiers(rawValue: 1), rightShift = Modifiers(rawValue: 2), control = Modifiers(rawValue: 4), option = Modifiers(rawValue: 8)
        /// The one a key is.
        static func of(_ code: UInt16) -> Modifiers {
            switch Int(code) {
            case kVK_Shift: .shift
            case kVK_RightShift: .rightShift
            case kVK_Control, kVK_RightControl: .control
            case kVK_RightOption: .option
            default: []
            }
        }
    }
    private struct Pressed { var code: UInt8?, stick: Stick = []; /// What Shift has to be, if it's not up to the user.
        var shift: Bool? }
    @ObservationIgnored private var held: [UInt16: Pressed] = [:]
    @ObservationIgnored private var order: [UInt16] = []
    @ObservationIgnored private var modifierKeys: Set<UInt16> = []
    @ObservationIgnored private var tapped: Set<UInt8> = []
    @ObservationIgnored private var buttons: Stick = []
    @ObservationIgnored private weak var host: EmulatorHost?
    @ObservationIgnored private var pads: [(id: SDL_JoystickID, pad: OpaquePointer)] = []
    /// What the controllers call themselves.
    private(set) var names: [String] = []
    /// A second controller's taken the mouse's place in the first port.
    @ObservationIgnored private var secondPad = false
    @ObservationIgnored private var plugged: [PortDevice] = []
    /// What's down, for the tests.
    @ObservationIgnored private(set) var pressed = Held()

    @ObservationIgnored private let shift = Keys.code("LSHIFT")!
    @ObservationIgnored private let rightShift = Keys.code("RSHIFT")!
    @ObservationIgnored private let control = Keys.code("CTRL")!
    @ObservationIgnored private let caps = Keys.code("CAPSLOCK")!

    private init() {
        guard SDL.controllers else { return }
        // SDL's events, looked for often enough for a controller.
        g_timeout_add(8, { _ in MainActor.assumeIsolated { InputCenter.shared.look() }; return 1 }, nil)
    }

    private func look() {
        var e = SDL_Event(), changed = false
        while SDL_PollEvent(&e) {
            switch SDL_EventType(rawValue: e.type) {
            case SDL_EVENT_GAMEPAD_ADDED:
                if let p = SDL_OpenGamepad(e.gdevice.which) { pads.append((e.gdevice.which, p)) }
                refresh()
            case SDL_EVENT_GAMEPAD_REMOVED:
                if let i = pads.firstIndex(where: { $0.id == e.gdevice.which }) { SDL_CloseGamepad(pads.remove(at: i).pad) }
                refresh()
            case SDL_EVENT_GAMEPAD_AXIS_MOTION, SDL_EVENT_GAMEPAD_BUTTON_DOWN, SDL_EVENT_GAMEPAD_BUTTON_UP: changed = true
            default: break
            }
        }
        if changed { update() }
    }
    private func refresh() {
        if pads.count < 2 { secondPad = false }
        names = pads.map { SDL_GetGamepadName($0.pad).map { String(cString: $0) } ?? "Controller" }
        update()
    }

    func attach(_ h: EmulatorHost?) { host = h; plugged = []; buttons = []; secondPad = false; update() }

    /// What's in the ports: the settings, but for a second controller when it's being used.
    private var ports: [PortDevice] {
        let s = AppSettings.shared
        return [secondPad && s.port1 == .mouse ? .joystick : s.port1, s.port2]
    }
    /// It's a different machine: tell it again.
    func replug() { plugged = []; update() }

    private var modifiers: Modifiers { modifierKeys.reduce(into: []) { $0.formUnion(.of($1)) } }

    /// What a key would press.
    private func translate(_ code: UInt16, _ characters: String?, _ plain: String?) -> Pressed? {
        let s = AppSettings.shared
        if s.keyboardJoystick, let j = JoystickKey.allCases.first(where: { s.joystickKeys[$0.rawValue] == code }) { return Pressed(stick: j.bit) }
        if let k = MacKey.same[code] { return Pressed(code: k) }
        if s.keyboardMode == .positions { return MacKey.positions[code].map { Pressed(code: $0) } }
        let british = Machine.shared.fittedROM?.isAmerican != true
        // With Control or Alternate it's the key that matters, not what it types.
        if !modifiers.isDisjoint(with: [.control, .option]) { return plain?.lowercased().first.flatMap { Keys.stroke($0, british: british) }.map { Pressed(code: $0.code) } ?? MacKey.positions[code].map { Pressed(code: $0) } }
        guard let c = characters?.first ?? plain?.first, let k = Keys.stroke(c, british: british) else { return MacKey.positions[code].map { Pressed(code: $0) } }
        // (The computer's Caps Lock has done its work already, so it's the letter that says.)
        return Pressed(code: k.code, shift: k.shift)
    }

    /// `characters` is what it types, and `plain` what it would with nothing else held.
    @discardableResult
    func keyDown(_ code: UInt16, characters: String?, plain: String?) -> Bool {
        if held[code] != nil { return true }
        guard let h = translate(code, characters, plain) else { return false }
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
    /// A Shift, Control, Caps Lock or the right Alt.
    func modifier(_ code: UInt16, down: Bool) {
        if down { modifierKeys.insert(code) } else { modifierKeys.remove(code) }
        switch Int(code) {
        case kVK_RightOption: if down { keyDown(code, characters: nil, plain: nil) } else { keyUp(code) }
        // (The computer's own Caps Lock does the work when characters are what matter.)
        case kVK_CapsLock: if down, AppSettings.shared.keyboardMode == .positions { tap([caps]) }
        default: break
        }
        update()
    }
    /// Presses some keys, for a moment.
    func tap(_ codes: Set<UInt8>, seconds: Double = 0.1) {
        tapped.formUnion(codes)
        update()
        Task { try? await Task.sleep(for: .seconds(seconds)); tapped.subtract(codes); update() }
    }
    func releaseKeys() { held.removeAll(); order.removeAll(); modifierKeys = []; buttons = []; update() }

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
        let m = modifiers
        k.keys = Set(held.values.compactMap(\.code)).union(tapped)
        // The last key typed has the say about Shift.
        let forced = order.reversed().lazy.compactMap { self.held[$0]?.shift }.first
        if forced ?? !m.isDisjoint(with: [.shift, .rightShift]) { k.keys.insert(m.contains(.rightShift) ? rightShift : shift) }
        if m.contains(.control) { k.keys.insert(control) }
        // The first player's stick goes in the second port, as the mouse has the first.
        for h in held.values { k.ports[1].formUnion(h.stick) }
        for (i, c) in pads.prefix(2).enumerated() {
            let port = 1 - i, was = k.ports[port]
            read(c.pad, player: i, &k)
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

    private func read(_ g: OpaquePointer, player: Int, _ k: inout Held) {
        let s = AppSettings.shared, port = 1 - player
        let x = axis(g, SDL_GAMEPAD_AXIS_LEFTX), y = axis(g, SDL_GAMEPAD_AXIS_LEFTY), down = { SDL_GetGamepadButton(g, $0) }
        let on = [down(SDL_GAMEPAD_BUTTON_DPAD_UP) || y < -0.5, down(SDL_GAMEPAD_BUTTON_DPAD_DOWN) || y > 0.5,
                  down(SDL_GAMEPAD_BUTTON_DPAD_LEFT) || x < -0.5, down(SDL_GAMEPAD_BUTTON_DPAD_RIGHT) || x > 0.5]
        let cursors = player == 0 && s.padDirections == .cursors
        for (i, o) in on.enumerated() where o {
            if cursors, let c = Keys.code(["up", "down", "left", "right"][i]) { k.keys.insert(c) } else { k.ports[port].insert([.up, .down, .left, .right][i]) }
        }
        for b in PadButton.allCases where isPressed(b, g) {
            guard let n = s.padButtons[b.rawValue] else { continue }
            if n.hasPrefix("joy ") { if let j = Stick.named.first(where: { $0.name == n.dropFirst(4) }) { k.ports[port].insert(j.bit) } } else if let c = Keys.code(n) { k.keys.insert(c) }
        }
    }
    private func axis(_ p: OpaquePointer, _ a: SDL_GamepadAxis) -> Double { max(-1, Double(SDL_GetGamepadAxis(p, a)) / 32767) }
    /// By where they are, and not what they're called.
    private func isPressed(_ b: PadButton, _ g: OpaquePointer) -> Bool {
        switch b {
        case .a: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_SOUTH)
        case .b: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_EAST)
        case .x: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_WEST)
        case .y: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_NORTH)
        case .leftShoulder: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_LEFT_SHOULDER)
        case .rightShoulder: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_RIGHT_SHOULDER)
        case .leftTrigger: axis(g, SDL_GAMEPAD_AXIS_LEFT_TRIGGER) > 0.5
        case .rightTrigger: axis(g, SDL_GAMEPAD_AXIS_RIGHT_TRIGGER) > 0.5
        case .menu: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_START)
        case .options: SDL_GetGamepadButton(g, SDL_GAMEPAD_BUTTON_BACK)
        }
    }
}
