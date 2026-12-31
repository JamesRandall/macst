import Foundation
import STKit
#if os(macOS)
import QuartzCore
#endif

/// Runs the ST on its own thread. Everything else talks to it with
/// `send` and `ask`, whose closures run there between frames, and reads
/// what it publishes under a lock.
final class EmulatorHost: @unchecked Sendable {
    struct Published {
        var picture = Picture()
        var now: UInt64 = 0
        var lights: Lights = []
        /// Clocks a second.
        var hz = 3_546_895.0
        var seconds: Double { Double(now) / hz }
        /// Of real time, lately.
        var speed = 0.0
        /// Hurrying: something's loading, or being typed.
        var hurrying = false
    }

    let audio = AudioOutput()
    private let condition = NSCondition()
    private var commands: [(ST) -> Void] = []
    private var state = Published()
    private var stopping = false
    private var paused = false
    private var unlimited = false
    private var hurryLoading = false
    private var input = Held()
    private var agentInput: Held?
    private var moved = (x: 0.0, y: 0.0)
    private var pointTo: (x: Double, y: Double)?
    private var driveNoises = true
    private var agentRun: (end: Double, done: ([String: Any]?) -> Void)?
    private var recorder: VideoRecorder?
    private var ended = false
    /// Why the debugger stopped it, until it goes on.
    private var stopped: [String: Any]?

    /// Called on the emulation thread. The first has whether an agent was running it.
    var onStop: (([String: Any], Bool) -> Void)?
    var onDiscsSaved: ((Error?) -> Void)?
    var onPrinted: (([UInt8]) -> Void)?

    init(st: ST, sound: Bool = true) {
        let t = Thread { [self] in loop(st) }
        t.name = "MacST"
        t.stackSize = 4 << 20
        t.qualityOfService = .userInteractive
        t.start()
        if sound, !AppSettings.isSelfTest { audio.start() }
    }

    // MARK: From other threads

    var published: Published { condition.lock(); defer { condition.unlock() }; return state }

    /// Says whether there's anybody to hear: not once it's been switched off.
    @discardableResult func send(_ body: @escaping (ST) -> Void) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard !ended else { return false }
        commands.append(body)
        condition.signal()
        return true
    }
    private static let off = STError("The ST’s been switched off.")
    /// Waits for the answer: not from the emulation thread.
    func ask<T>(_ body: @escaping (ST) throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        var r: Result<T, Error>!
        guard send({ s in r = Result { try body(s) }; done.signal() }) else { throw Self.off }
        done.wait()
        return try r.get()
    }
    func answer<T: Sendable>(_ body: @escaping @Sendable (ST) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { c in
            if !send({ s in c.resume(with: Result { try body(s) }) }) { c.resume(throwing: Self.off) }
        }
    }

    var isPaused: Bool {
        get { condition.lock(); defer { condition.unlock() }; return paused }
        set { condition.lock(); paused = newValue; if !newValue { stopped = nil }; condition.signal(); condition.unlock() }
    }
    /// Whether it's stopped, and why if the debugger did it.
    var stop: (Bool, [String: Any]?) { condition.lock(); defer { condition.unlock() }; return (paused, stopped) }
    var isUnlimited: Bool {
        get { condition.lock(); defer { condition.unlock() }; return unlimited }
        set { condition.lock(); unlimited = newValue; condition.unlock() }
    }
    /// Goes as fast as the Mac can manage while a floppy's turning.
    func setHurryLoading(_ on: Bool) { condition.lock(); hurryLoading = on; condition.unlock() }
    func setDriveNoises(_ on: Bool) { condition.lock(); driveNoises = on; condition.unlock() }
    func setInput(_ k: Held) { condition.lock(); input = k; condition.unlock() }
    func moveMouse(dx: Double, dy: Double) { condition.lock(); moved = (moved.x + dx, moved.y + dy); pointTo = nil; condition.unlock() }
    /// Where the pointer should go: hires pixels and lines of the whole frame.
    func point(x: Double, y: Double) { condition.lock(); pointTo = (x, y); condition.unlock() }
    func setRecorder(_ r: VideoRecorder?) { condition.lock(); recorder = r; condition.unlock() }

    func shutDown() {
        condition.lock()
        stopping = true
        condition.signal()
        while !ended { condition.wait() }
        condition.unlock()
        audio.stop()
    }

    /// Runs for an agent: for so long, with its keys, whether or not it was paused; then as before.
    func advance(seconds: Double, input: Held?) -> [String: Any]? {
        let done = DispatchSemaphore(value: 0)
        var why: [String: Any]?
        let sent = send { [self] s in
            condition.lock()
            agentInput = input
            agentRun = (Double(s.now) / s.hz + seconds, { why = $0; done.signal() })
            condition.unlock()
        }
        if sent { done.wait() }
        return why
    }

    private func finishAgentRun(_ why: [String: Any]?) {
        condition.lock()
        let r = agentRun
        agentRun = nil
        agentInput = nil
        condition.unlock()
        r?.done(why)
    }

    // MARK: The emulation thread

    private func loop(_ s: ST) {
        var sound = [Float](repeating: 0, count: 16384)
        let drives = DriveSounds()
        var printed: UInt64 = 0
        var pressed = Held()
        var wroteAt = 0.0
        var due = CACurrentMediaTime(), last = s.now, shownAt = 0.0, hurryUntil = 0.0, startingSince = 0.0
        var measured = (wall: due, clocks: last)
        publish(s, fresh: true)
        while true {
            condition.lock()
            while commands.isEmpty, !stopping, paused, agentRun == nil {
                condition.unlock()
                // (What's been written is safe even if it's never resumed.)
                save(s)
                condition.lock()
                if commands.isEmpty, !stopping, paused, agentRun == nil { condition.wait() }
                due = CACurrentMediaTime()
            }
            let todo = commands
            commands.removeAll()
            let (stop, still) = (stopping, paused && agentRun == nil)
            condition.unlock()
            for c in todo { c(s) }
            // (They may have moved its clock, as a saved state does: that time isn't to be waited for.)
            if !todo.isEmpty { last = s.now }
            if stop {
                save(s)
                // Whoever asked while it was finishing gets an answer; and after that, nobody can ask.
                while true {
                    condition.lock()
                    let late = commands
                    commands.removeAll()
                    if late.isEmpty { ended = true; condition.broadcast() }
                    condition.unlock()
                    if late.isEmpty { return finishAgentRun(nil) }
                    for c in late { c(s) }
                }
            }
            if still {
                if !todo.isEmpty { publish(s, fresh: true) }
                continue
            }
            if !todo.isEmpty { condition.lock(); let again = !commands.isEmpty; condition.unlock(); if again { continue } }

            condition.lock()
            let want = agentInput ?? input, run = agentRun, recorder = self.recorder, limitless = unlimited, hurryDiscs = hurryLoading, noises = driveNoises
            let (by, to) = (moved, pointTo)
            (moved, pointTo) = ((0, 0), nil)
            condition.unlock()
            if want != pressed { s.hold(want, was: pressed); pressed = want }
            if by != (0, 0) { s.mouse(dx: by.x, dy: by.y) }
            if let to { s.point(x: to.x, y: to.y) }

            let hz = s.hz
            if s.now < last { last = s.now }
            var budget = UInt64(hz / 40)
            if let run { budget = min(budget, UInt64(max(1, run.end * hz - Double(s.now)))) }
            let why = s.run(clocks: budget)

            let t = CACurrentMediaTime()
            let lights = s.lights
            // (Nobody wants to watch the system start each time they try a program. But not for ever, as it may have crashed.)
            if !lights.contains(.starting) { startingSince = 0 } else if startingSince == 0 { startingSince = t }
            if lights.contains(.typing) || startingSince > 0 && t - startingSince < 12 || hurryDiscs && !lights.isDisjoint(with: .floppies) { hurryUntil = t + 0.05 }
            // (Not while a key's held: a tap would last long enough there to repeat.)
            let noKeys = pressed.keys.isEmpty
            let hurrying = t < hurryUntil && recorder == nil && noKeys
            let fast = limitless || hurrying

            let n = s.takeAudio(&sound)
            if n > 0 {
                sound.withUnsafeMutableBufferPointer { b in
                    let b = UnsafeMutableBufferPointer(rebasing: b[0..<n])
                    if noises { drives?.mix(b, motors: lights.rawValue >> 1 & 3, steps: s.steps) }
                    if !fast { audio.push(UnsafeBufferPointer(b)) }
                    recorder?.add(sound: UnsafeBufferPointer(b))
                }
            }
            // (Flat out, there's no need to show every frame.)
            let show = why != .ran && (!fast || t - shownAt > 1 / 60.0) || why == .debugger
            if show { shownAt = t }
            publish(s, fresh: show, lights: lights, hurrying: hurrying)
            if why == .frame, let recorder { recorder.add(s.picture(), at: Double(s.now) / hz) }

            // Discs are saved when they've been left alone for a second.
            if s.unsaved == 0 || lights.contains(.writing) || wroteAt == 0 { wroteAt = t } else if t - wroteAt > 1 { save(s); wroteAt = t }
            if s.printed != printed {
                let r = s.object("printer", ["since": s.printed < printed ? 0 : printed])
                printed = s.printed
                onPrinted?(bytes(r["hex"]))
            }

            if why == .debugger {
                let reason = s.object("stop_reason")
                condition.lock(); paused = true; stopped = reason; let agent = agentRun != nil; condition.unlock()
                if agent { finishAgentRun(reason) }
                onStop?(reason, agent)
                continue
            }
            if let run, Double(s.now) / hz >= run.end - 1 / hz { finishAgentRun(nil) }

            // Keeping time: by the clock, leaning on how much sound is waiting.
            if t - measured.wall > 0.5 {
                let speed = Double(s.now &- min(measured.clocks, s.now)) / hz / (t - measured.wall)
                condition.lock(); state.speed = speed; condition.unlock()
                measured = (t, s.now)
            }
            if fast { due = t; last = s.now; continue }
            var step = Double(s.now &- last) / hz
            last = s.now
            if audio.started { step *= 1 + min(0.01, max(-0.01, (audio.waiting - 0.07) * 0.2)) }
            due += step
            let wait = due - CACurrentMediaTime()
            if wait > 0.0005 { Thread.sleep(forTimeInterval: wait) } else if wait < -0.25 { due = CACurrentMediaTime() }
        }
    }

    /// Puts what's been written to discs into their files.
    private func save(_ s: ST) {
        let u = s.unsaved
        guard u != 0 else { return }
        let r = Result {
            if u & 3 != 0 { try s.command("save_floppies") }
            if u & 16 != 0 { try s.command("save_hard_discs") }
        }
        if case .failure(let e) = r { onDiscsSaved?(e) } else { onDiscsSaved?(nil) }
    }

    private func publish(_ s: ST, fresh: Bool, lights: Lights? = nil, hurrying: Bool = false) {
        let p = fresh ? s.picture() : nil, now = s.now, hz = s.hz
        condition.lock(); defer { condition.unlock() }
        if let p { state.picture = p }
        (state.now, state.hz) = (now, hz)
        if let lights { state.lights = lights }
        state.hurrying = hurrying
    }
}

/// The core's hex, as bytes.
func bytes(_ hex: Any?) -> [UInt8] {
    let d = (hex as? String ?? "").utf8.map { $0 > 57 ? ($0 | 32) - 87 : $0 - 48 }
    return stride(from: 0, to: d.count & ~1, by: 2).map { d[$0] << 4 | d[$0 + 1] }
}
