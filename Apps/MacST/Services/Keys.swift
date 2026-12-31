import Foundation
import STKit
#if os(macOS)
import Carbon.HIToolbox
#endif

// What there is to choose between for the keyboard, the mouse and the
// controllers. (Each system's InputCenter does the work: the keys' numbers
// are the Mac's on both.)

/// How the Mac's keys become the ST's.
enum KeyboardMode: String, CaseIterable, Identifiable {
    /// What's typed is what the Mac's keys say, whichever keys the ST needed for it.
    case characters
    /// Each key's the one in the same place on an ST.
    case positions
    var id: Self { self }
    var name: String { self == .characters ? "What the \(Platform.computer)’s keys say" : "Where they are on an ST" }
}

/// How the Mac's mouse is the ST's.
enum MouseMode: String, CaseIterable, Identifiable {
    /// The ST's pointer goes to the Mac's.
    case follow
    /// A click gives the mouse to the ST, until it's released.
    case capture
    var id: Self { self }
    var name: String { self == .follow ? "Follows the \(Platform.computer)’s pointer" : "Captured by a click" }
}

/// The joystick on the keyboard.
enum JoystickKey: String, CaseIterable, Identifiable {
    case up, down, left, right, fire
    var id: Self { self }
    var name: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
    var bit: Stick { Stick.named.first { $0.name == rawValue }!.bit }
    static let standard: [String: UInt16] = [
        "up": UInt16(kVK_UpArrow), "down": UInt16(kVK_DownArrow), "left": UInt16(kVK_LeftArrow), "right": UInt16(kVK_RightArrow),
        "fire": UInt16(kVK_Space),
    ]
}

/// What a game controller's stick and D-pad do.
enum PadDirections: String, CaseIterable, Identifiable {
    case joystick, cursors
    var id: Self { self }
    var name: String { self == .joystick ? "The joystick" : "The cursor keys" }
}

enum PadButton: String, CaseIterable, Identifiable {
    case a, b, x, y, leftShoulder, rightShoulder, leftTrigger, rightTrigger, menu, options
    var id: Self { self }
    var name: String {
        switch self {
        case .a: "A, or Cross"
        case .b: "B, or Circle"
        case .x: "X, or Square"
        case .y: "Y, or Triangle"
        case .leftShoulder: "Left shoulder"
        case .rightShoulder: "Right shoulder"
        case .leftTrigger: "Left trigger"
        case .rightTrigger: "Right trigger"
        case .menu: "Menu"
        case .options: "Options"
        }
    }
    /// "joy " and a joystick's button, or a key's name.
    static let standard = ["a": "joy fire", "b": "SPACE", "x": "joy fire", "y": "RETURN", "rightTrigger": "joy fire", "leftShoulder": "F1", "rightShoulder": "F2", "menu": "SPACE", "options": "ESC"]
}

enum MacKey {
    /// Keys that are the same in both modes.
    private static let always: [Int: String] = [
        kVK_UpArrow: "UP", kVK_DownArrow: "DOWN", kVK_LeftArrow: "LEFT", kVK_RightArrow: "RIGHT", kVK_Return: "RETURN", kVK_Delete: "BACKSPACE", kVK_ForwardDelete: "DEL",
        kVK_Escape: "ESC", kVK_Tab: "TAB", kVK_Space: "SPACE", kVK_Option: "ALT", kVK_RightOption: "ALT", kVK_ANSI_KeypadEnter: "ENTER", kVK_Help: "INSERT", kVK_PageUp: "HELP", kVK_PageDown: "UNDO", kVK_End: "UNDO", kVK_Home: "HOME",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_ANSI_Keypad0: "NUM0", kVK_ANSI_Keypad1: "NUM1", kVK_ANSI_Keypad2: "NUM2", kVK_ANSI_Keypad3: "NUM3", kVK_ANSI_Keypad4: "NUM4", kVK_ANSI_Keypad5: "NUM5",
        kVK_ANSI_Keypad6: "NUM6", kVK_ANSI_Keypad7: "NUM7", kVK_ANSI_Keypad8: "NUM8", kVK_ANSI_Keypad9: "NUM9", kVK_ANSI_KeypadDecimal: "NUM.", kVK_ANSI_KeypadMinus: "NUM-",
        kVK_ANSI_KeypadPlus: "NUM+", kVK_ANSI_KeypadMultiply: "NUM*", kVK_ANSI_KeypadDivide: "NUM/", kVK_ANSI_KeypadClear: "NUM(", kVK_ANSI_KeypadEquals: "NUM)",
    ]
    private static let placed: [Int: String] = [
        kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9", kVK_ANSI_0: "0",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Q: "Q", kVK_ANSI_W: "W", kVK_ANSI_E: "E", kVK_ANSI_R: "R", kVK_ANSI_T: "T", kVK_ANSI_Y: "Y", kVK_ANSI_U: "U",
        kVK_ANSI_I: "I", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]", kVK_ANSI_A: "A", kVK_ANSI_S: "S", kVK_ANSI_D: "D",
        kVK_ANSI_F: "F", kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'",
        kVK_ANSI_Backslash: "HASH", kVK_ANSI_Z: "Z", kVK_ANSI_X: "X", kVK_ANSI_C: "C", kVK_ANSI_V: "V", kVK_ANSI_B: "B", kVK_ANSI_N: "N", kVK_ANSI_M: "M",
        kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Grave: "`", kVK_ISO_Section: "LESS",
    ]
    static let same = coded(always), positions = coded(always.merging(placed) { a, _ in a })
    private static func coded(_ m: [Int: String]) -> [UInt16: UInt8] {
        Dictionary(uniqueKeysWithValues: m.compactMap { k, n in Keys.code(n).map { (UInt16(k), $0) } })
    }
}
