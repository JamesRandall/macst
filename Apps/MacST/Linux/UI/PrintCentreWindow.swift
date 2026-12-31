import STKit
import CGtk
import Foundation

extension PrintCentre {
    /// Dots for a dot-matrix printer, from the desktop's typewriter face.
    static func dots() -> [UInt8] {
        var out: [UInt8] = []
        for code in 32..<128 {
            guard let s = cairo_image_surface_create(CAIRO_FORMAT_ARGB32, 64, 64), let context = cairo_create(s) else { return [] }
            defer { cairo_destroy(context); cairo_surface_destroy(s) }
            let c = Cairo(context), letter = String(UnicodeScalar(UInt8(code))), font = "Monospace Medium 40px"
            let m = c.measure("M", font: font)
            // A letter's space, and as much of the line as letters use.
            c.scale(64 / m.width, 64 / (m.height * 0.86))
            c.color(1, 1, 1)
            c.text(letter, x: 0, y: -m.height * 0.09, font: font)
            cairo_surface_flush(s)
            let p = cairo_image_surface_get_data(s)!, stride = Int(cairo_image_surface_get_stride(s))
            for y in 0..<8 {
                var bits: UInt8 = 0
                for x in 0..<8 {
                    var sum = 0
                    for v in 0..<8 { for u in 0..<8 { sum += Int(p[(y * 8 + v) * stride + (x * 8 + u) * 4 + 3]) } }
                    if sum > 64 * 80 { bits |= 0x80 >> UInt8(x) }
                }
                out.append(bits)
            }
        }
        return out
    }
    /// On the computer's printer, by the desktop's own dialog.
    func printHere() {
        let p = pages, dots = font, size = settings.paper.size
        let paper = PrintDialog.Paper(id: ["a4": "iso_a4", "letter": "na_letter"][settings.paper.rawValue] ?? "fanfold", name: settings.paper.displayName, size: size)
        PrintDialog.print("Printed by \(App.name)", pages: p.pageCount, on: paper) { i, cairo in p.draw(page: i, in: cairo, font: dots) }
    }
}

@MainActor
enum PrintCentreWindow {
    private static var centre: PrintCentre { .shared }

    static func make() -> Window {
        var zoom = 1.0, sheets: [DrawingArea] = []
        let styles = PrintSettings.Style.allCases, papers = PrintSettings.Paper.allCases
        let style = ToggleGroup(styles.map(\.displayName), selected: styles.firstIndex(of: centre.settings.style) ?? 0) { if centre.settings.style != styles[$0] { centre.settings.style = styles[$0] } }.tooltip("Clean type, or dots as a dot-matrix printer makes them")
        let paper = DropDown(papers.map(\.displayName), selected: papers.firstIndex(of: centre.settings.paper) ?? 0) { if centre.settings.paper != papers[$0] { centre.settings.paper = papers[$0] } }.tooltip("The paper it’s printed on")
        let all = Box(.vertical, spacing: 18).margin(24).align(horizontal: GTK_ALIGN_CENTER), scroller = ScrolledWindow(all).expand().style("desk")
        func size() { let p = centre.settings.paper.size; for s in sheets { s.contentSize(width: Int32(Double(p.width) * zoom), height: Int32(Double(p.height) * zoom)); s.queueDraw() } }
        let slider = Scale(value: 1, range: 0.5...2, step: 0.05) { zoom = $0; size() }.drawValue(false).size(width: 110).tooltip("Zoom").accessibleLabel("Zoom")
        let export = Button(icon: "document-save-as-symbolic") { centre.exportPDF() }.tooltip("Save it as a PDF"), print = Button(icon: "printer-symbolic") { centre.printHere() }.tooltip("Print it on the computer’s printer")
        let clear = Button(icon: "user-trash-symbolic") { centre.clear() }.tooltip("Throw the paper away")
        let none = StatusPage(icon: "printer-symbolic", title: "Nothing Printed", description: "What’s sent to the printer port comes out here. Alternate and Help together print the screen, and most programs have a Print of their own.")
        let title = WindowTitle("Print Centre")
        let w = toolWindow("Print Centre", 760, 760, header: HeaderBar(title: title).start(style).end(clear).end(print).end(export), Box(.vertical) {
            Overlay(scroller) { none }
            Box(.horizontal, spacing: 10) { Label("Paper", style: "dim-label"); paper; Spacer(); Label("Zoom", style: "dim-label"); slider }.expand(vertical: false).style("bar")
        })
        w.minimumSize(width: 660, height: 480)
        w.track {
            let p = centre.pages, n = p.pageCount, empty = centre.bytes.isEmpty
            (none.isVisible, scroller.isVisible) = (empty, true)
            none.setStyle("background", true)
            title.subtitle = empty ? "" : "\(n) page\(n == 1 ? "" : "s")"
            for b in [export, print, clear] { b.isEnabled = !empty }
            if sheets.count != n || empty {
                all.removeAll()
                sheets = empty ? [] : (0..<n).map { i in
                    // (Drawn by the same code as the PDF.)
                    DrawingArea { c, w, h in
                        let p = centre.pages, paper = p.settings.paper.size
                        guard i < p.pageCount else { return }
                        c.scale(w / Double(paper.width), h / Double(paper.height))
                        p.draw(page: i, in: c.context, font: centre.font)
                    }.style("sheet")
                }
                sheets.forEach(all.append)
            }
            for (i, s) in sheets.enumerated() { s.accessibleLabel("Page \(i + 1): \(p.text(page: i))") }
            size()
        }
        return w
    }
}
