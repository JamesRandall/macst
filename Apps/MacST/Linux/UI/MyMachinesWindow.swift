import STKit
import CGtk
import Foundation

@MainActor
enum MyMachinesWindow {
    private static var machines: MyMachines { .shared }

    static func make() -> Window {
        var selected: String?
        let start = Button("Start") { if let e = machines.entries.first(where: { $0.id == selected }) { machines.start(e) } }.style("suggested-action").enabled(false)
        let wall = FlowBox(spacing: 24, minColumns: 1, maxColumns: 6), none = StatusPage(icon: "computer-symbolic", title: "No Machines Yet", description: "Create one here, or set the ST up as you like it and choose Machine ▸ Save to My Machines…",
                                                                                        child: Button("Create Machine…") { CreateMachine.show { _ in } }.style("pill", "suggested-action").align(horizontal: GTK_ALIGN_CENTER)).expand()
        gtk_flow_box_set_homogeneous(cast(wall.widget), 1)
        var tiles: [(id: String, tile: Widget)] = []
        func choose(_ id: String?) {
            selected = id
            for t in tiles { t.tile.setStyle("chosen", t.id == id) }
            start.isEnabled = tiles.contains { $0.id == id }
        }
        wall.track {
            tiles = machines.entries.map { e in (e.id, tile(e) { choose(e.id) }) }
            wall.set(tiles.map(\.tile))
            wall.isVisible = !tiles.isEmpty
            none.isVisible = tiles.isEmpty
            choose(selected)
        }
        let body = Box(.vertical, spacing: 20) {
            Box(.vertical, spacing: 4) {
                Label("My Machines", style: "title-1").xalign(0)
                Label("STs kept as you set them up: the model, processor, memory, drives, ROM and hard discs. Double-click one to start it.", style: "dim-label").xalign(0).wrap()
            }
            none
            wall.align(vertical: GTK_ALIGN_START)
        }.margin(28)
        machines.reload()
        let bar = HeaderBar().start(Button("Create Machine…") { CreateMachine.show { choose($0) } }).start(Button("Import…") { machines.importFile() }).end(start)
        let w = toolWindow("My Machines", 900, 600, header: bar, ScrolledWindow(body, horizontal: GTK_POLICY_NEVER).expand())
        w.minimumSize(width: 700, height: 420)
        return w
    }

    private static func tile(_ e: MyMachines.Entry, _ choose: @escaping () -> Void) -> Widget {
        let picture = e.picture
        let art = DrawingArea(width: 250, height: 203) { c, w, h in
            c.roundedRectangle(0, 0, w, h, radius: 10)
            c.clip()
            if let i = picture {
                // (Filling it.)
                let by = max(w / Double(i.width), h / Double(i.height)), pw = Double(i.width) * by, ph = Double(i.height) * by
                c.image(i, x: (w - pw) / 2, y: (h - ph) / 2, width: pw, height: ph)
            } else { c.rectangle(0, 0, w, h); c.shade((0, 0), (0, h), [(Look.blue, 0.5), (Look.purple, 0.2)]) }
        }
        let over = Overlay(art) { if picture == nil { Icon(e.setup.info.icon, size: 64).align(horizontal: GTK_ALIGN_CENTER, vertical: GTK_ALIGN_CENTER).canTarget(false) } }
        let b = Button(child: Box(.vertical, spacing: 6) {
            over
            Label(e.name, style: "heading").xalign(0).ellipsize()
            Label("\(e.setup.info.title) · \(e.setup.summary)", style: "caption", "dim-label").xalign(0).wrap().lines(2).ellipsize().maxWidthChars(34)
        }, choose).style("choice").accessibleLabel(e.name).align(horizontal: GTK_ALIGN_START, vertical: GTK_ALIGN_START)
        let twice = ClickGesture()
        twice.phase(GTK_PHASE_CAPTURE)
        twice.onPressed { n, _, _ in if n == 2 { MainLoop.after(0) { machines.start(e) } } }
        b.add(twice)
        b.onContextClick { x, y in
            choose()
            contextMenu(b, x, y, [("Start", { machines.start(e) }), ("", nil), ("Rename…", { Ask.words("Rename Machine", nil, e.name, "_Rename") { if !$0.isEmpty { machines.rename(e, $0) } } }),
                                  ("Duplicate", { _ = try? machines.add(e.name + " copy", e.setup) }), ("Export…", { machines.export(e) }), ("", nil), ("Move to Trash", { machines.remove(e) })])
        }
        return b
    }
}

/// Configure Machine's pages, for one that isn't there yet.
@MainActor
enum CreateMachine {
    @discardableResult
    static func show(page: Int = 0, over: Widget? = nil, _ done: @escaping @MainActor (String) -> Void) -> Dialog {
        let d = Draft(MachineSetup()) { nil }, name = Entry(text: "My ST").expand(horizontal: true).accessibleLabel("Name"), about = Label("", style: "dim-label").ellipsize()
        about.track { about.text = "\(d.setup.info.title) · \(d.setup.summary)" }
        let toasts = Bin(), wrong = Label("", style: "error").wrap().visible(false)
        let tabs = SetupPages.tabs(d, names: ["Model", "CPU & Memory", "Floppies & TV", "ROM", "Hard Discs"], selected: page) { wrong.text = $0; wrong.isVisible = true }
        toasts.child = Box(.vertical, spacing: 10) {
            Box(.horizontal, spacing: 12) { name; about }.margin(horizontal: 24)
            tabs.group.align(horizontal: GTK_ALIGN_CENTER)
            tabs.stack
            wrong.margin(10)
        }
        let create = Button("Create").style("suggested-action"), cancel = Button("Cancel")
        name.onChanged { create.isEnabled = !$0.isEmpty }
        let dialog = Dialog(title: "Create a Machine", content: ToolbarView(content: toasts).top(HeaderBar().showsWindowButtons(start: false, end: false).start(cancel).end(create)), width: 780, height: 640)
        cancel.onClicked { dialog.close() }
        create.onClicked { do { done(try MyMachines.shared.add(name.text, d.setup)); dialog.close() } catch { wrong.text = error.localizedDescription; wrong.isVisible = true } }
        dialog.defaultWidget(create)
        dialog.present(over: over ?? Ask.parent)
        return dialog
    }
}
