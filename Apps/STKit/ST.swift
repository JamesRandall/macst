import CST
import Foundation

public typealias JSON = [String: Any]
/// For taking something between threads that's only ever used by one at a time.
public struct Box<T>: @unchecked Sendable {
    public let value: T
    public init(_ v: T) { value = v }
}

public struct STError: LocalizedError, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A whole frame, blanking and all.
public struct Picture: Sendable {
    /// RGBA, a byte each.
    public var pixels: [UInt32] = [0xFF00_0000]
    /// 1024 across a line, of medium resolution's; or 896 of the mono monitor's.
    public var width = 1
    /// Rows: one for each line.
    public var rows = 1
    /// From the mono monitor: high resolution, in square pixels.
    public var isMono = false
    /// 0 low, 1 medium, 2 high.
    public var resolution = 0
    /// What a monitor shows.
    public var screen = Area(80, 23, 768, 286)
    /// Where the picture itself is, inside its borders, if nothing's been done to them.
    public var inside = Area(144, 63, 640, 200)
    /// Where there's been a picture.
    public var used = Area(144, 63, 640, 200)
    public var isNTSC = false
    public var number: UInt64 = 0
    public init() {}

    /// Part of it: in its pixels across, and lines down.
    public struct Area: Sendable, Equatable {
        public var x: Double, y: Double, width: Double, height: Double
        public init(_ x: Double, _ y: Double, _ width: Double, _ height: Double) { (self.x, self.y, self.width, self.height) = (x, y, width, height) }
        public var right: Double { x + width }
        public var bottom: Double { y + height }
    }
    /// All that isn't blanking.
    public var everything: Area { isMono ? screen : isNTSC ? Area(56, 12, 912, 247) : Area(56, 16, 912, 294) }
    public var lines: Double { Double(rows) }
    /// How tall a line is, for a pixel's width.
    public var lineHeight: Double { isMono ? 1 : isNTSC ? 2.4 : 2 }
}

/// What a joystick port can have in it.
public enum PortDevice: String, CaseIterable, Sendable, Identifiable, Codable {
    case mouse, joystick, nothing
    public var id: Self { self }
    public var name: String {
        switch self {
        case .mouse: "Mouse"
        case .joystick: "Joystick"
        case .nothing: "Nothing"
        }
    }
}

/// What's held on a joystick or a mouse.
public struct Stick: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }
    public static let up = Stick(rawValue: 1), down = Stick(rawValue: 2), left = Stick(rawValue: 4), right = Stick(rawValue: 8)
    public static let fire = Stick(rawValue: 16), leftButton = fire, rightButton = Stick(rawValue: 32)
    /// By the core's names for them.
    public static let named: [(name: String, bit: Stick)] = [("up", .up), ("down", .down), ("left", .left), ("right", .right), ("fire", .fire)]
}

/// Everything that's held: keys by the ST's codes for them, and what's on the two ports.
public struct Held: Sendable, Equatable {
    public var keys: Set<UInt8> = []
    public var ports: [Stick] = [[], []]
    public init() {}
    public init(keys: Set<UInt8>, ports: [Stick] = [[], []]) { (self.keys, self.ports) = (keys, ports) }
}

public enum Keys {
    /// Every key's name and code, as the core has them.
    public static let named: [(name: String, code: UInt8)] = ((try? ST.command("keys")) as? [[String: Any]] ?? []).map { ($0["name"] as? String ?? "", UInt8($0["code"] as? Int ?? 0)) }
    private static let byName = Dictionary(named.map { ($0.name.lowercased(), $0.code) }, uniquingKeysWith: { a, _ in a })
    public static func code(_ name: String) -> UInt8? { byName[name.lowercased()] }

    public struct Stroke: Sendable { public let code: UInt8, shift: Bool }
    private static func layout(british: Bool) -> [Character: Stroke] {
        let all = (32..<127).map { Character(UnicodeScalar($0)) } + [Character("£")]
        let l = (try? ST.command("character", ["text": String(all), "british": british])) as? [Any] ?? []
        var d: [Character: Stroke] = [:]
        for (c, s) in zip(all, l) {
            guard let s = s as? [String: Any], let code = s["code"] as? Int else { continue }
            d[c] = Stroke(code: UInt8(code), shift: s["shift"] as? Bool ?? false)
        }
        return d
    }
    private static let british = layout(british: true), american = layout(british: false)
    /// Control, the Shifts and Alternate.
    public static let modifiers: Set<UInt8> = [0x1D, 0x2A, 0x36, 0x38]
    /// The keys that type a character, on a British or an American ST: they've put some of them in different places.
    public static func stroke(_ c: Character, british isBritish: Bool = true) -> Stroke? { (isBritish ? british : american)[c] }
}

public struct Lights: OptionSet, Sendable, Hashable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }
    public static let power = Lights(rawValue: 1), writing = Lights(rawValue: 32), hardDisc = Lights(rawValue: 64), typing = Lights(rawValue: 128)
    public static let capsLock = Lights(rawValue: 256), halted = Lights(rawValue: 512)
    /// A program's been put in, and the system hasn't got as far as loading it.
    public static let starting = Lights(rawValue: 1024)
    /// Any of the motors.
    public static let floppies = Lights(rawValue: 6)
    public static func drive(_ n: Int) -> Lights { Lights(rawValue: 2 << UInt32(n)) }
}

/// An ST: the Rust core's session. Not thread-safe: use it from one thread at a time.
public final class ST: @unchecked Sendable {
    public enum Stop: Int32 { case ran, frame, debugger }
    public static let thumbnailSize = (width: Int(ST_THUMB_WIDTH), height: Int(ST_THUMB_HEIGHT))
    public static let soundRate = 48_000.0
    /// Samples of each channel for an oscilloscope.
    public static let scopeLength = 1024

    private let s: OpaquePointer

    /// As the core's `set_machine` takes it: a model, the ROM's path, and what's different from how it was sold.
    public init(machine: [String: Any]) throws {
        var error: UnsafeMutablePointer<CChar>?
        let json = String(decoding: try JSONSerialization.data(withJSONObject: machine), as: UTF8.self)
        guard let made = st_new(json, &error) else { throw STError(Self.take(error) ?? "The ST couldn’t start.") }
        s = made
    }

    deinit { st_free(s) }

    private static func take(_ p: UnsafeMutablePointer<CChar>?) -> String? {
        guard let p else { return nil }
        defer { st_string_free(p) }
        return String(cString: p)
    }

    /// Its clocks, a second: they're what time's counted in. (8 MHz, whatever the processor's.)
    public var hz: Double { st_hz(s) }
    public var frameRate: Double { st_rate(s) }
    public func run(clocks: UInt64) -> Stop { Stop(rawValue: st_run(s, clocks)) ?? .ran }
    public var now: UInt64 { st_now(s) }

    public func picture() -> Picture {
        var f = STFrame()
        st_frame(s, &f)
        var p = Picture()
        guard let px = f.pixels else { return p }
        (p.width, p.rows, p.number) = (Int(f.width), Int(f.rows), f.number)
        (p.isMono, p.isNTSC, p.resolution) = (f.mono, f.ntsc, Int(f.resolution))
        p.pixels = Array(UnsafeBufferPointer(start: px, count: p.width * p.rows))
        p.screen = Picture.Area(Double(f.view.0), Double(f.view.1), Double(f.view.2), Double(f.view.3))
        p.inside = Picture.Area(Double(f.origin.0), Double(f.origin.1), 640, f.mono ? 400 : 200)
        p.used = f.left < f.right && f.top < f.bottom ? Picture.Area(Double(f.left), Double(f.top), Double(f.right - f.left), Double(f.bottom - f.top)) : p.inside
        return p
    }

    /// 48 kHz, left and right.
    public func takeAudio(_ buffer: inout [Float]) -> Int {
        buffer.withUnsafeMutableBufferPointer { st_audio(s, $0.baseAddress!, $0.count) }
    }
    /// The four channels' latest samples, one after another.
    public func scope() -> [Int8] {
        var b = [Int8](repeating: 0, count: 4 * Self.scopeLength)
        st_scope(s, &b)
        return b
    }

    public func key(_ code: UInt8, down: Bool) { st_key(s, code, down) }
    public func mouse(dx: Double, dy: Double) { st_mouse(s, dx, dy) }
    /// Sends the pointer somewhere: pixels and lines, in the whole frame.
    public func point(x: Double, y: Double) { st_point(s, x, y) }
    public func port(_ n: Int, _ held: Stick) { st_port(s, UInt8(n), held.rawValue) }
    /// Changes what's held from one thing to another.
    public func hold(_ h: Held, was: Held) {
        for k in was.keys.subtracting(h.keys) { key(k, down: false) }
        // (The likes of Shift go down before what they're for.)
        for k in h.keys.subtracting(was.keys).sorted(by: { (Keys.modifiers.contains($0) ? 0 : 1, $0) < (Keys.modifiers.contains($1) ? 0 : 1, $1) }) { key(k, down: true) }
        for i in 0..<2 where h.ports[i] != was.ports[i] { port(i, h.ports[i]) }
    }

    public var lights: Lights { Lights(rawValue: st_lights(s)) }
    /// How often each drive's head has stepped.
    public var steps: [UInt32] { var n: [UInt32] = [0, 0]; st_steps(s, &n); return n }
    /// Drives whose disc isn't as its file is; bit 4 is hard discs.
    public var unsaved: UInt32 { st_unsaved(s) }
    public var printed: UInt64 { st_printed(s) }
    public var screenText: String { Self.take(st_screen_text(s)) ?? "" }

    // MARK: Commands

    private static func command(_ s: OpaquePointer?, _ name: String, _ arguments: [String: Any]) throws -> Any {
        let json = try JSONSerialization.data(withJSONObject: arguments)
        let reply = take(st_command(s, name, String(decoding: json, as: UTF8.self))) ?? "{}"
        let r = try JSONSerialization.jsonObject(with: Data(reply.utf8)) as? [String: Any] ?? [:]
        if let e = r["error"] as? String { throw STError(e) }
        return r["ok"] ?? NSNull()
    }

    @discardableResult
    public func command(_ name: String, _ arguments: [String: Any] = [:]) throws -> Any { try Self.command(s, name, arguments) }
    public func object(_ name: String, _ arguments: [String: Any] = [:]) -> [String: Any] {
        (try? command(name, arguments)) as? [String: Any] ?? [:]
    }
    public func list(_ name: String, _ arguments: [String: Any] = [:]) -> [[String: Any]] {
        (try? command(name, arguments)) as? [[String: Any]] ?? []
    }
    /// The few commands that don't need a machine: "look", "image", "new_disc", "new_hard_disc", "rom", "models", "config", "keys", "character".
    @discardableResult
    public static func command(_ name: String, _ arguments: [String: Any] = [:]) throws -> Any { try command(nil, name, arguments) }

    /// Memory as the processor sees it, but without setting anything off.
    public func peek(_ address: UInt32, _ count: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: count)
        st_peek(s, address, &b, count)
        return b
    }
    @discardableResult
    public func poke(_ address: UInt32, _ bytes: [UInt8]) -> Bool { st_poke(s, address, bytes, bytes.count) }

    // MARK: States

    public func saveState() -> Data {
        var n = 0
        guard let p = st_save_state(s, &n) else { return Data() }
        defer { st_bytes_free(p, n) }
        return Data(bytes: p, count: n)
    }
    public func loadState(_ d: Data) throws {
        let e = d.withUnsafeBytes { st_load_state(s, $0.bindMemory(to: UInt8.self).baseAddress!, $0.count) }
        if let e = Self.take(e) { throw STError(e) }
    }

    public func thumbnail(_ index: Int) -> (at: UInt64, pixels: [UInt32]) {
        var p = [UInt32](repeating: 0, count: Self.thumbnailSize.width * Self.thumbnailSize.height)
        return (st_thumbnail(s, index, &p), p)
    }
}
