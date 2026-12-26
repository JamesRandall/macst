import AppKit
import STKit
import PDFKit
import SwiftUI

/// Everything the ST has printed, on paper.
@MainActor @Observable
final class PrintCentre {
    static let shared = PrintCentre()
    private(set) var bytes: [UInt8] = []
    private(set) var pages = Printout([])
    var settings = PrintSettings() { didSet { lay() } }
    @ObservationIgnored private var laying = false
    /// Dots for a dot-matrix printer: eight by eight, from the Mac's own typewriter face.
    @ObservationIgnored let font: [UInt8] = {
        var out: [UInt8] = []
        let f = NSFont.monospacedSystemFont(ofSize: 40, weight: .medium)
        for code in 32..<128 {
            guard let c = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return [] }
            c.scaleBy(x: 64 / 26, y: 64 / 46)
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(UnicodeScalar(UInt8(code))), attributes: [.font: f, .foregroundColor: NSColor.white]))
            c.textPosition = CGPoint(x: 1, y: 11)
            CTLineDraw(line, c)
            let p = c.data!.assumingMemoryBound(to: UInt8.self)
            for y in 0..<8 {
                var bits: UInt8 = 0
                for x in 0..<8 {
                    var sum = 0
                    for v in 0..<8 { for u in 0..<8 { sum += Int(p[(y * 8 + v) * 64 + x * 8 + u]) } }
                    if sum > 64 * 80 { bits |= 0x80 >> UInt8(x) }
                }
                out.append(bits)
            }
        }
        return out
    }()

    func print(_ b: [UInt8]) {
        bytes += b
        bytes.removeFirst(max(0, bytes.count - 4_000_000))
        guard !laying else { return }
        laying = true
        Task { try? await Task.sleep(for: .milliseconds(120)); laying = false; lay() }
    }
    private func lay() { pages = Printout(bytes, settings: settings) }
    func clear() { bytes = []; lay() }

    var pdf: Data { pages.pdf(font: font, title: "Printed by MacST") }
    func exportPDF() {
        let p = NSSavePanel()
        p.allowedContentTypes = [.pdf]
        p.nameFieldStringValue = "Printout.pdf"
        if p.runModal() == .OK, let u = p.url { do { try pdf.write(to: u) } catch { Machine.shared.error = error.localizedDescription } }
    }
    func printOnMac() {
        guard let document = PDFDocument(data: pdf) else { return }
        let info = NSPrintInfo.shared
        info.paperSize = settings.paper.size
        (info.topMargin, info.bottomMargin, info.leftMargin, info.rightMargin) = (0, 0, 0, 0)
        document.printOperation(for: info, scalingMode: .pageScaleToFit, autoRotate: false)?.run()
    }
}

struct PrintCentreWindow: View {
    @State private var centre = PrintCentre.shared
    @State private var zoom = 1.0

    var body: some View {
        Group {
            if centre.bytes.isEmpty {
                ContentUnavailableView("Nothing Printed", systemImage: "printer", description: Text("What’s sent to PAR: or PRT: comes out here. In a Shell: copy S:Startup-Sequence to PRT:"))
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(spacing: 18) {
                        ForEach(0..<centre.pages.pageCount, id: \.self) { i in
                            PageView(printout: centre.pages, index: i, font: centre.font)
                                .frame(width: centre.settings.paper.size.width * zoom, height: centre.settings.paper.size.height * zoom)
                                .shadow(color: .black.opacity(0.25), radius: 6, y: 2)
                        }
                    }.padding(24)
                }
                .background(Color(nsColor: .underPageBackgroundColor))
            }
        }
        .frame(minWidth: 660, minHeight: 480)
        .navigationTitle("Print Centre")
        .navigationSubtitle(centre.bytes.isEmpty ? "" : "\(centre.pages.pageCount) page\(centre.pages.pageCount == 1 ? "" : "s")")
        .toolbar {
            ToolbarItemGroup {
                Picker("Style", selection: $centre.settings.style) { ForEach(PrintSettings.Style.allCases, id: \.self) { Text($0.displayName).tag($0) } }.pickerStyle(.segmented).help("Clean type, or dots as a dot-matrix printer makes them")
                Picker("Paper", selection: $centre.settings.paper) { ForEach(PrintSettings.Paper.allCases, id: \.self) { Text($0.displayName).tag($0) } }.help("The paper it’s printed on")
                Slider(value: $zoom, in: 0.5...2) { Text("Zoom") }.frame(width: 110).help("Zoom")
            }
            ToolbarItemGroup {
                Button { centre.exportPDF() } label: { Label("Export PDF", systemImage: "square.and.arrow.up") }.help("Save it as a PDF")
                Button { centre.printOnMac() } label: { Label("Print", systemImage: "printer") }.help("Print it on the Mac’s printer")
                Button { centre.clear() } label: { Label("Clear", systemImage: "trash") }.help("Throw the paper away")
            }
        }
    }
}

/// One page, drawn by the same code as the PDF.
private struct PageView: View {
    let printout: Printout, index: Int, font: [UInt8]
    var body: some View {
        Canvas { context, size in
            context.withCGContext { cg in
                let paper = printout.settings.paper.size
                cg.scaleBy(x: size.width / paper.width, y: size.height / paper.height)
                // SwiftUI's canvas is top-down; the page is drawn bottom-up.
                cg.translateBy(x: 0, y: paper.height)
                cg.scaleBy(x: 1, y: -1)
                if index < printout.pageCount { printout.draw(page: index, in: cg, font: font) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Page \(index + 1)")
        .accessibilityValue(index < printout.pageCount ? printout.text(page: index) : "")
    }
}
