import STKit
import MetalKit
import SwiftUI
import UniformTypeIdentifiers

/// The monitor: the Metal view, taking the keyboard and dropped files.
struct ScreenView: NSViewRepresentable {
    let machine: Machine

    func makeNSView(context: Context) -> ScreenMTKView {
        let v = ScreenMTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        v.colorPixelFormat = .bgra8Unorm
        v.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        v.preferredFramesPerSecond = 120
        v.machine = machine
        if let d = v.device, let r = Renderer(device: d, format: v.colorPixelFormat) {
            v.renderer = r
            v.delegate = r
        }
        v.registerForDraggedTypes([.fileURL])
        return v
    }
    func updateNSView(_ v: ScreenMTKView, context: Context) {}
}

final class ScreenMTKView: MTKView {
    var renderer: Renderer?
    weak var machine: Machine?

    override var acceptsFirstResponder: Bool { true }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        window?.acceptsMouseMovedEvents = true
        if let window { NotificationCenter.default.addObserver(self, selector: #selector(resigned), name: NSWindow.didResignKeyNotification, object: window) }
    }
    @objc private func resigned() { isCaptured = false; InputCenter.shared.releaseKeys() }
    override func resignFirstResponder() -> Bool { isCaptured = false; InputCenter.shared.releaseKeys(); return true }

    // MARK: The mouse

    /// The mouse is the ST's, until it's released.
    var isCaptured = false {
        didSet {
            guard isCaptured != oldValue else { return }
            CGAssociateMouseAndMouseCursorPosition(isCaptured ? 0 : 1)
            if isCaptured { NSCursor.hide() } else { NSCursor.unhide() }
            machine?.mouseCaptured = isCaptured
            if isCaptured { machine?.say("The mouse is the ST’s: ⌃⌘M gets it back") }
        }
    }
    private var follows: Bool { AppSettings.shared.mouseMode == .follow }
    private var wantsMouse: Bool { AppSettings.shared.port1 == .mouse && machine?.isOn == true }
    private var pointerHidden = false { didSet { if pointerHidden != oldValue { if pointerHidden { NSCursor.hide() } else { NSCursor.unhide() } } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for a in trackingAreas { removeTrackingArea(a) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseExited(with e: NSEvent) { pointerHidden = false }
    override func mouseMoved(with e: NSEvent) { moved(e) }
    override func mouseDragged(with e: NSEvent) { moved(e) }
    override func rightMouseDragged(with e: NSEvent) { moved(e) }
    override func otherMouseDragged(with e: NSEvent) { moved(e) }

    private func moved(_ e: NSEvent) {
        guard wantsMouse, window?.isKeyWindow == true else { pointerHidden = false; return }
        if isCaptured { return InputCenter.shared.mouseMoved(dx: e.deltaX, dy: e.deltaY) }
        guard follows, let p = spot(e) else { pointerHidden = false; return }
        pointerHidden = p.inside
        InputCenter.shared.point(x: p.x, y: p.y)
    }
    /// Where that is in the ST's frame, or the nearest place to it.
    private func spot(_ e: NSEvent) -> (x: Double, y: Double, inside: Bool)? {
        guard let r = renderer else { return nil }
        let p = convert(e.locationInWindow, from: nil)
        let f = r.place(in: bounds.size)
        guard f.width > 1 else { return nil }
        let u = (p.x - f.minX) / f.width, v = (isFlipped ? p.y - f.minY : bounds.height - p.y - f.minY) / f.height
        let a = r.area
        return (a.x + min(1, max(0, u)) * a.width, a.y + min(1, max(0, v)) * a.height, (0...1).contains(u) && (0...1).contains(v))
    }
    private var clicked: [Int: Stick] = [:]
    private func press(_ e: NSEvent, _ b: Stick) {
        window?.makeFirstResponder(self)
        guard wantsMouse else { return }
        if !follows, !isCaptured { isCaptured = true; return }
        moved(e)
        clicked[e.buttonNumber] = b
        InputCenter.shared.mouse(b, down: true)
    }
    private func release(_ e: NSEvent) { if let b = clicked.removeValue(forKey: e.buttonNumber) { InputCenter.shared.mouse(b, down: false) } }
    // (Control and a click is the right button, for those without one.)
    override func mouseDown(with e: NSEvent) { press(e, e.modifierFlags.contains(.control) ? .rightButton : .leftButton) }
    override func mouseUp(with e: NSEvent) { release(e) }
    override func rightMouseDown(with e: NSEvent) { press(e, .rightButton) }
    override func rightMouseUp(with e: NSEvent) { release(e) }
    override func otherMouseDown(with e: NSEvent) { press(e, .rightButton) }
    override func otherMouseUp(with e: NSEvent) { release(e) }

    // MARK: The keyboard

    override func keyDown(with e: NSEvent) {
        if e.modifierFlags.contains(.command) { return super.keyDown(with: e) }
        if !InputCenter.shared.keyDown(e.keyCode, characters: e.characters, plain: e.charactersIgnoringModifiers, modifiers: e.modifierFlags), !e.isARepeat { super.keyDown(with: e) }
    }
    override func keyUp(with e: NSEvent) { InputCenter.shared.keyUp(e.keyCode) }
    override func flagsChanged(with e: NSEvent) { InputCenter.shared.flags(e.keyCode, e.modifierFlags) }
    // (Edit ▸ Copy and Paste.)
    @objc func copy(_ sender: Any?) { machine?.copyText() }
    @objc func paste(_ sender: Any?) { machine?.paste() }

    private func dropped(_ i: NSDraggingInfo) -> URL? {
        (i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first
    }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { dropped(i).map(Machine.canOpen) == true ? .copy : [] }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        guard let u = dropped(i) else { return false }
        machine?.open(u)
        return true
    }
}
