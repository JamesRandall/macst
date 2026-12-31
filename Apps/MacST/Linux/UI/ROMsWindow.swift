import STKit
import CGtk
import Foundation

// The ROMs window: somewhere to drop them that finds TOSes in whatever lands on it, what it
// found, and the ROMs there are.

extension ROMAdder {
    func choose() { Platform.chooseSeveral([], "Choose TOS ROMs, or ZIP or LHA archives") { u in Task { await self.add(u) } } }
    func chooseFolder() { FileDialogs.chooseFolder(title: "Choose a folder of ROMs") { u in if let u { Task { await self.add([u]) } } } }
}

@MainActor
enum ROMsWindow {
    private static var m: Machine { .shared }
    private static var adder: ROMAdder { .shared }
    private static var settings: AppSettings { .shared }

    static func make() -> Window {
        let which = Label("", style: "heading").xalign(0).expand(horizontal: true), list = Box(.vertical, spacing: 8)
        var shown = ""
        list.track {
            let number = settings.romsNumber, model = m.setup.info, best = AppSettings.roms.best(for: m.setup)
            which.text = "ROM for the \(model.title)"
            let key = "\(number) \(model.name) \(best?.id ?? "") \(best?.country ?? "")"
            guard key != shown else { return }
            shown = key
            list.set {
                card(nil, "Automatic", "The best there is for the \(model.title): \(best?.name ?? "none")", nil)
                for r in AppSettings.roms.all { card(r, r.name, caption(r, model), r.isBuiltIn ? nil : trust(r.known), warns: !r.suits(model)) }
            }
        }
        // The ST goes on with the ROM it was switched on with until it's told otherwise.
        let now = Label("", style: "heading").xalign(0).ellipsize(), restart = Button("") { attempt { try m.fit(m.setup, borrowed: m.isBorrowed); Windows.open(.console) } }.style("suggested-action").align(vertical: GTK_ALIGN_CENTER)
        let bar = Box(.horizontal, spacing: 12) {
            Icon("dialog-warning-symbolic", size: 24)
            Box(.vertical, spacing: 2) { now; Label("Restarting is as switching off and on. Discs stay in their drives.", style: "dim-label").xalign(0).wrap() }.expand(horizontal: true)
            restart
        }.style("bar")
        bar.track {
            _ = settings.romsNumber
            let fitted = m.fittedROM, next = AppSettings.roms.rom(for: m.setup)
            bar.isVisible = m.isOn && fitted != nil && next != nil && fitted?.id != next?.id
            now.text = "The ST’s still running \(fitted?.name ?? "")"
            restart.label = "Restart with \(next?.name ?? "")"
        }
        let w = toolWindow("ROMs", 640, 640, Box(.vertical) {
            Box(.vertical, spacing: 14) {
                dropZone()
                results()
                Box(.horizontal) { which; Button("Show in Files") { Platform.open(AppSettings.roms.folder) }.style("flat") }
                ScrolledWindow(list, horizontal: GTK_POLICY_NEVER).expand()
                Label("Each model remembers its own choice. ROMs you add are copied into MacST’s own folder, so the originals can go anywhere afterwards.", style: "caption", "dim-label").xalign(0).wrap()
            }.margin(20)
            bar
        })
        w.minimumSize(width: 560, height: 480)
        return w
    }

    private static func dropZone() -> Widget {
        let title = Label("", style: "heading").xalign(0), busy = Spinner()
        var over = false
        let zone = Box(.horizontal, spacing: 16) {
            Icon("application-x-firmware-symbolic", size: 34)
            Box(.vertical, spacing: 4) {
                title
                Label("ROM images, the separate files of a set of chips, a folder of them, or a ZIP or LHA archive.", style: "caption", "dim-label").xalign(0).wrap()
            }.expand(horizontal: true)
            busy
            Box(.vertical, spacing: 6) { Button("Choose…") { adder.choose() }; Button("Folder…") { adder.chooseFolder() } }.align(vertical: GTK_ALIGN_CENTER)
        }.style("drop-here").accessibleLabel("Drop TOS ROMs here")
        func say() { title.text = adder.adding ? "Looking for ROMs…" : over ? "Drop to add" : "Drop TOS ROMs here"; busy.isVisible = adder.adding }
        zone.track { say() }
        zone.add(DropTarget.files { u, _, _ in Task { await adder.add(u) }; return true }.onHover { over = $0; say() })
        return zone
    }

    /// What the last lot had in it: ROMs, and anything that wasn't one, with the reason.
    private static func results() -> Widget {
        let box = Bin()
        func line(_ icon: Widget, _ a: String, _ b: String) -> Widget {
            Box(.horizontal, spacing: 8) { icon.align(vertical: GTK_ALIGN_START); Box(.vertical, spacing: 1) { Label(a, style: "heading").xalign(0).ellipsize(PANGO_ELLIPSIZE_MIDDLE); Label(b, style: "caption", "dim-label").xalign(0).wrap() } }
        }
        box.track {
            box.isVisible = adder.report != nil
            box.child = adder.report.map { r in
                Box(.vertical, spacing: 8) {
                    Box(.horizontal) { Label(r.summary, style: "heading").xalign(0).expand(horizontal: true); Button(icon: "window-close-symbolic") { adder.clear() }.style("flat").tooltip("Dismiss") }
                    for f in r.found { line(trust(f.known), f.name, (f.had ? "Already in your ROMs" : "Added") + " · from \(f.origin)") }
                    for x in r.rejected { line(Icon("dialog-warning-symbolic").style("warning"), x.name, x.why) }
                }.margin(14).wrapped("card").expand(vertical: false)
            }
        }
        return box
    }

    /// A dump that's known to be good, or one that only looks like a TOS.
    private static func trust(_ known: Bool) -> Widget {
        Icon(known ? "object-select-symbolic" : "dialog-question-symbolic").style(known ? "success" : "accent")
            .tooltip(known ? "A known good dump" : "It says it’s a TOS, but it isn’t a dump MacST knows: it may be patched")
    }

    private static func attempt(_ f: () throws -> Void) { do { try f() } catch { Ask.tell("That didn’t work", error.localizedDescription) } }

    private static func card(_ r: ROMLibrary.ROM?, _ title: String, _ detail: String, _ mark: Widget?, warns: Bool = false) -> Widget {
        let id = r?.id ?? "", about = Label(detail, style: "caption").xalign(0).wrap()
        about.style(warns ? "warns" : "dim-label")
        let b = Button(child: Box(.horizontal, spacing: 12) {
            Box(.vertical, spacing: 2) { Box(.horizontal, spacing: 6) { Label(title, style: "heading").xalign(0).ellipsize(); if let mark { mark } }; about }.expand(horizontal: true)
        }) { m.choose(rom: id) }.style("choice")
        b.track { b.setStyle("chosen", m.setup.rom == id) }
        guard let r, !r.isBuiltIn else { return b }
        b.onContextClick { x, y in contextMenu(b, x, y, [("Show in Files", { Platform.reveal(r.url) }), ("Move to Trash", { remove(r) })]) }
        return Box(.horizontal, spacing: 6) { b.expand(horizontal: true); Button(icon: "user-trash-symbolic") { remove(r) }.style("flat").align(vertical: GTK_ALIGN_CENTER).tooltip("Remove (MacST’s copy goes to the Trash)") }
    }
    private static func remove(_ r: ROMLibrary.ROM) {
        attempt { try AppSettings.roms.remove(r) }
        if m.setup.rom == r.id { m.choose(rom: "") }
        settings.romsNumber += 1
    }
    private static func caption(_ r: ROMLibrary.ROM, _ m: STModel) -> String {
        if r.isBuiltIn { return "Built in, and free. For every model, but it doesn’t run everything Atari’s does" }
        let l = STModel.all.filter { r.suits($0) }.map(\.short)
        return ["\(r.version >> 8).\(String(format: "%02X", r.version & 0xFF))", r.date, "\(r.size / 1024)K", r.suits(m) ? l.joined(separator: ", ") : "Not for the \(m.title): it’s for \(l.joined(separator: ", "))"].joined(separator: " · ")
    }
}
