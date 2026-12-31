#if os(macOS)
import AppKit
import STKit
import UniformTypeIdentifiers

typealias PlatformImage = NSImage

/// What the shared code asks of the system it's on: here, AppKit. (Linux's is in Linux/Platform.swift.)
@MainActor
enum Platform {
    /// What to call it, and its shortcuts' key.
    nonisolated static let computer = "Mac", key = "⌘"

    /// For `choose`: any sort of picture.
    static let pictures = ["*pictures*"]

    /// Asks for a file, and does something with it if there is one.
    static func choose(_ extensions: [String], _ message: String? = nil, _ then: @escaping @MainActor (URL) -> Void) {
        let p = NSOpenPanel()
        p.allowedContentTypes = extensions == pictures ? [.image] : types(extensions)
        if let message { p.message = message }
        if p.runModal() == .OK, let u = p.url { then(u) }
    }
    static func types(_ l: [String]) -> [UTType] { l.compactMap { UTType(filenameExtension: $0) } }
    static func save(as name: String, _ message: String? = nil, _ then: @escaping @MainActor (URL) -> Void) {
        let p = NSSavePanel()
        p.allowedContentTypes = types([(name as NSString).pathExtension])
        p.nameFieldStringValue = name
        if let message { p.message = message }
        if p.runModal() == .OK, let u = p.url { then(u) }
    }
    static func noteRecent(_ u: URL) { NSDocumentController.shared.noteNewRecentDocumentURL(u) }
    static func copy(_ i: CGImage) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([NSImage(cgImage: i, size: .zero)])
    }
    static func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
    /// What's on the clipboard, if it's words.
    static func text(_ then: @escaping @MainActor (String) -> Void) { if let s = NSPasteboard.general.string(forType: .string) { then(s) } }

    static func tell(_ e: Error) { NSAlert(error: e).runModal() }
    /// Asks for some words.
    static func ask(_ title: String, _ about: String, _ words: String, _ action: String, _ then: @escaping @MainActor (String) -> Void) {
        let a = NSAlert(), f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        (a.messageText, a.informativeText, f.stringValue) = (title, about, words)
        a.accessoryView = f
        a.addButton(withTitle: action)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        if a.runModal() == .alertFirstButtonReturn { then(f.stringValue) }
    }
    static func trash(_ u: URL) throws { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }

    /// Filling so much, in grey: a byte a dot.
    static func grey(_ u: URL, width w: Int, height h: Int) -> [UInt8]? {
        guard let i = NSImage(contentsOf: u)?.cgImage(forProposedRect: nil, context: nil, hints: nil), i.width > 0, i.height > 0,
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        let by = max(Double(w) / Double(i.width), Double(h) / Double(i.height)), size = CGSize(width: Double(i.width) * by, height: Double(i.height) * by)
        c.interpolationQuality = .high
        c.draw(i, in: CGRect(x: (Double(w) - size.width) / 2, y: (Double(h) - size.height) / 2, width: size.width, height: size.height))
        return c.data.map { Array(UnsafeRawBufferPointer(start: $0, count: w * h)) }
    }

    static func image(at u: URL) -> PlatformImage? { NSImage(contentsOf: u) }
    static func png(_ i: PlatformImage) -> Data? { i.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } }

    /// Whether Shift's down, if it's this key that's being pressed.
    static func shifted(_ key: Int) -> Bool? {
        guard let e = NSApp.currentEvent, e.type == .keyDown, Int(e.keyCode) == key else { return nil }
        return e.modifierFlags.contains(.shift)
    }
}
#endif
