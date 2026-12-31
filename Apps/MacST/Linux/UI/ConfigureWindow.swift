import STKit
import CGtk
import Foundation
import Observation

/// A machine that's being thought about: fitting it restarts the ST, as
/// switching off and on would, so nothing changes until Restart.
@MainActor @Observable
final class Draft {
    var setup: MachineSetup
    /// What's there now, to mark: nothing, for one that's being made.
    @ObservationIgnored let fitted: () -> MachineSetup?
    init(_ s: MachineSetup, fitted: @escaping () -> MachineSetup?) { (setup, self.fitted) = (s, fitted) }
}

/// Machine ▸ Configure Machine: the model, processor, memory, drives, ROM and
/// hard discs in one place.
@MainActor
enum ConfigureWindow {
    static let pages = ["Model", "CPU & Memory", "Monitor & Floppies", "ROM", "Hard Discs"]
    private static var m: Machine { .shared }

    static func make() -> Window { make(page: 0) }
    static func make(page: Int, draft from: MachineSetup? = nil) -> Window {
        let d = Draft(from ?? m.setup) { m.setup }
        let title = Label("", style: "title-2").xalign(0), about = Label("", style: "dim-label").xalign(0).ellipsize(), icon = Icon("computer-symbolic", size: 36)
        let menu = MenuButton(label: "Configuration", menu: Menu {
            MenuSection { MenuItem("Save to My Machines…", "app.save-machine"); MenuItem("My Machines", "app.machines") }
            MenuSection { MenuItem("As It Was Sold", "win.as-sold") }
        }).align(vertical: GTK_ALIGN_CENTER)
        let tabs = SetupPages.tabs(d, names: pages, selected: page) { Ask.tell("Configure Machine", $0) }
        let what = Label("", style: "heading").xalign(0), why = Label("", style: "dim-label").xalign(0).wrap()
        let restart = Button("") {
            do { if d.setup.model != m.setup.model { try m.replace(with: d.setup) } else { try m.fit(d.setup) } } catch { Ask.tell("Configure Machine", error.localizedDescription) }
        }.style("suggested-action").align(vertical: GTK_ALIGN_CENTER)
        let bar = Box(.horizontal, spacing: 12) {
            Icon("dialog-warning-symbolic", size: 24)
            Box(.vertical, spacing: 2) { what; why }.expand(horizontal: true)
            Button("Revert") { d.setup = m.setup }.align(vertical: GTK_ALIGN_CENTER)
            restart
        }.style("bar")
        let w = toolWindow("Configure Machine", 800, 700, Box(.vertical) {
            Box(.horizontal, spacing: 16) { icon; Box(.vertical, spacing: 2) { title; about }.expand(horizontal: true); menu }.margin(top: 8, bottom: 14, start: 24, end: 24)
            tabs.group.align(horizontal: GTK_ALIGN_CENTER).margin(bottom: 8)
            tabs.stack
            bar
        })
        w.minimumSize(width: 720, height: 500)
        let sold = w.action("as-sold") { let h = d.setup.hardDiscs; d.setup = d.setup.info.asSold; d.setup.hardDiscs = h }
        w.track {
            let s = d.setup, now = m.setup, other = s.model != now.model
            _ = AppSettings.shared.romsNumber
            title.text = s.info.title
            icon.name = s.info.icon
            about.text = [s.summary, AppSettings.roms.rom(for: s)?.name].compactMap { $0 }.joined(separator: " · ")
            bar.isVisible = s != now
            what.text = other ? "Restart as the \(s.info.title)" : "Restart to fit the changes"
            why.text = other ? "A new machine, with nothing in its floppy drives." : "As switching off and on: what’s in memory is lost. Floppies stay in their drives."
            restart.label = m.isOn ? "Restart Machine" : "Fit"
            sold.isEnabled = s != s.info.asSold
        }
        // (It may be changed from elsewhere.)
        var last = m.setup
        w.track { let now = m.setup; if now != last { last = now; MainLoop.after(0) { d.setup = now } } }
        return w
    }
}

extension STModel {
    var icon: String { name.hasPrefix("mega") ? "computer-symbolic" : "input-keyboard-symbolic" }
}

/// The pages, for Configure Machine and for one that isn't there yet.
@MainActor
enum SetupPages {
    typealias Fail = @MainActor (String) -> Void

    static func tabs(_ d: Draft, names: [String], selected: Int = 0, _ fail: @escaping Fail) -> Tabs {
        let all = [models(d), processor(d), drives(d), roms(d, fail), hardDiscs(d, fail)]
        return Tabs(zip(names, all).map { ($0, ScrolledWindow($1.margin(top: 12, bottom: 20, start: 24, end: 24), horizontal: GTK_POLICY_NEVER)) }, selected: selected)
    }

    // MARK: Pieces

    private static func heading(_ title: String?, _ about: String) -> Widget {
        Box(.vertical, spacing: 2) { if let title { Label(title, style: "title-4").xalign(0) }; Label(about, style: "dim-label").xalign(0).wrap() }.expand(horizontal: true)
    }
    private static func grid(_ cards: [Widget], columns: UInt32) -> Widget {
        let f = FlowBox(spacing: 12, minColumns: 2, maxColumns: columns)
        gtk_flow_box_set_homogeneous(cast(f.widget), 1)
        f.set(cards)
        return f.align(vertical: GTK_ALIGN_START)
    }
    struct Tag { let text: String, ste: Bool; init(_ t: String, ste: Bool = false) { (text, self.ste) = (t, ste) } }
    /// Something that can be fitted.
    private static func card(_ icon: String, _ title: String, _ subtitle: String?, _ detail: String?, _ tags: [Tag], width: Int32 = 200, chosen: @escaping () -> Bool, fitted: @escaping () -> Bool, _ choose: @escaping () -> Void) -> Button {
        let little = subtitle == nil && detail == nil, mark = Label(little ? "✓" : "Fitted", style: "fitted").align(vertical: GTK_ALIGN_CENTER).tooltip("Fitted")
        let b = Button(child: Box(.vertical, spacing: 6) {
            Box(.horizontal, spacing: 8) { Icon(icon); Label(title, style: "heading").xalign(0).ellipsize().expand(horizontal: true); mark }
            if let subtitle { Label(subtitle, style: "caption", "dim-label").xalign(0).ellipsize() }
            if let detail { Label(detail, style: "dim-label").xalign(0).wrap().maxWidthChars(24) }
            if !tags.isEmpty {
                Spacer().expand(vertical: true)
                Box(.horizontal, spacing: 4) { for t in tags { let l = Label(t.text, style: "tag"); l.style(t.ste ? "ste" : "plain") } }
            }
        }, choose).style("choice").size(width: width)
        b.track { let on = chosen(); b.setStyle("chosen", on); mark.isVisible = fitted(); b.accessibleLabel(title + (on ? ", chosen" : "")) }
        return b
    }

    // MARK: The pages

    private static func models(_ d: Draft) -> Widget {
        Box(.vertical, spacing: 10) {
            heading(nil, "Each model remembers its own processor, memory, drives, ROM and hard discs. For games the 1040STFM’s the one; for those that say STE, the 1040STE.")
            grid(STModel.all.map { m in
                card(m.icon, m.title, "\(m.year)", m.about, [Tag(MachineSetup.size(m.asSold.memory))] + (m.isSTE ? [Tag("STE", ste: true)] : []) + (m.asSold.blitter ? [Tag("Blitter")] : []),
                     chosen: { d.setup.model == m.name }, fitted: { _ = d.setup; return d.fitted()?.model == m.name }) {
                    // A model brings back what was last fitted to it.
                    if m.name != d.setup.model { d.setup = AppSettings.shared.setup(for: m.name) }
                }
            }, columns: 3)
        }
    }

    private struct CPU { let name: String, mhz: Double, about: String; var fpu = false }
    private static let accelerators = [CPU(name: "68000", mhz: 16, about: "An accelerator with a cache."), CPU(name: "68010", mhz: 8, about: "Dropped into the socket. Most of TOS doesn’t mind."),
                                       CPU(name: "68030", mhz: 40, about: "The PAK everyone wanted.", fpu: true), CPU(name: "68040", mhz: 40, about: "Quick, and hot.", fpu: true), CPU(name: "68060", mhz: 60, about: "The fastest there was.", fpu: true)]
    private static func processor(_ d: Draft) -> Widget {
        let page = Bin()
        var shown = ""
        // (What there is depends on the model.)
        page.track {
            let m = d.setup.info
            guard m.name != shown else { return }
            shown = m.name
            let sold = m.asSold, all = [CPU(name: sold.cpu, mhz: sold.mhz, about: "As it came.", fpu: sold.fpu)] + accelerators.filter { !($0.name == sold.cpu && $0.mhz == sold.mhz) }
            let its = { () -> MachineSetup? in d.fitted().flatMap { $0.model == d.setup.model ? $0 : nil } }
            let fpu = CheckButton("A 68882, for floating-point sums") { if d.setup.fpu != $0 { d.setup.fpu = $0 } }
            fpu.track { fpu.isVisible = d.setup.cpu == "68030"; fpu.isOn = d.setup.fpu }
            let blitter = SwitchRow("Blitter", subtitle: "Copies and combines blocks of memory by itself. The desktop uses it if it’s there.") { if d.setup.blitter != $0 { d.setup.blitter = $0 } }
            blitter.track { blitter.isOn = d.setup.blitter; blitter.isEnabled = !d.setup.info.isSTE }
            let clock = SwitchRow("Battery-backed clock", subtitle: "It’s set by your computer’s.") { if d.setup.clock != $0 { d.setup.clock = $0 } }
            clock.track { clock.isOn = d.setup.clock }
            page.child = Box(.vertical, spacing: 24) {
                Box(.vertical, spacing: 10) {
                    heading("Processor", "Nearly every game counts on the 68000 at 8 MHz. GEM programs are glad of more, and EmuTOS is happy with any of these: Atari’s TOS isn’t, past the 68010.")
                    grid(all.enumerated().map { i, c in
                        card("application-x-firmware-symbolic", c.name, "\(c.mhz.formatted(.number.precision(.fractionLength(0...1)))) MHz", c.about, i == 0 ? [Tag("As sold")] : [], width: 160,
                             chosen: { d.setup.cpu == c.name && d.setup.mhz == c.mhz }, fitted: { its()?.cpu == c.name && its()?.mhz == c.mhz }) { var s = d.setup; (s.cpu, s.mhz, s.fpu) = (c.name, c.mhz, c.fpu); d.setup = s }
                    }, columns: 4)
                    fpu
                }
                Box(.vertical, spacing: 10) {
                    heading("Memory", "Half a megabyte does for the first games, and one for nearly all the rest. Some demos and STE games want more.")
                    grid([512, 1024, 2048, 2560, 4096].map { n in
                        card("application-x-firmware-symbolic", MachineSetup.size(n), nil, nil, sold.memory == n ? [Tag("As sold")] : [], width: 110, chosen: { d.setup.memory == n }, fitted: { its()?.memory == n }) { d.setup.memory = n }
                    }, columns: 5)
                }
                PreferencesGroup(title: "Other Chips", description: "What came with some models, and could be fitted to others.") { blitter; clock }
            }
        }
        return page
    }

    private static func drives(_ d: Draft) -> Widget {
        func monitor(_ icon: String, _ title: String, _ rate: String, _ about: String, mono: Bool, ntsc: Bool) -> Widget {
            card(icon, title, rate, about, [], chosen: { d.setup.mono == mono && (mono || d.setup.ntsc == ntsc) }, fitted: { false }) { var s = d.setup; (s.mono, s.ntsc) = (mono, ntsc); d.setup = s }
        }
        return Box(.vertical, spacing: 24) {
            Box(.vertical, spacing: 10) {
                heading("Monitor", "It was one or the other: the mono one only does high resolution, and the colour one can’t. Games want the colour one, and nearly everything serious the mono.")
                grid([monitor("video-display-symbolic", "Colour", "50 pictures a second", "320 by 200 in 16 colours, or 640 by 200 in 4.", mono: false, ntsc: false),
                      monitor("video-display-symbolic", "Colour, American", "60 pictures a second", "The same, with less of a border. European games may run fast.", mono: false, ntsc: true),
                      monitor("video-display-symbolic", "Mono", "71 pictures a second", "640 by 400 in black and paper white, and steady as a rock.", mono: true, ntsc: false)], columns: 3)
            }
            Box(.vertical, spacing: 10) {
                heading("Floppy Drives", "With two, the second disc of a game goes in by itself.")
                for n in 0..<2 {
                    let g = ToggleGroup(["None", "Double density, 720K", "High density, 1.44 MB"], selected: d.setup.floppies[n]) { v in
                        guard d.setup.floppies[n] != v else { return }
                        var f = d.setup.floppies
                        f[n] = v
                        if f[0] == 0 { f[1] = 0 }
                        d.setup.floppies = f
                    }
                    let _ = g.track { g.selected = d.setup.floppies[n]; g.isEnabled = n == 0 || d.setup.floppies[0] != 0 }
                    Box(.horizontal, spacing: 10) { Icon("media-floppy-symbolic"); Label(Machine.drive(n)).widthChars(4).xalign(0); g }
                }
            }
        }
    }

    private static func roms(_ d: Draft, _ fail: @escaping Fail) -> Widget {
        let page = Bin()
        var shown = ""
        page.track {
            let number = AppSettings.shared.romsNumber, roms = AppSettings.roms, m = d.setup.info, best = roms.best(for: d.setup), key = "\(number) \(m.name) \(best?.id ?? "") \(best?.country ?? "")"
            guard key != shown else { return }
            shown = key
            let cards = [card("starred-symbolic", "Automatic", best.map { "Now: \($0.name)" }, "The best there is for the \(m.title).", [], chosen: { d.setup.rom.isEmpty }, fitted: { _ = d.setup; return d.fitted()?.rom.isEmpty == true }) { d.setup.rom = "" }]
                + roms.all.map { r in
                    let c = card(r.isBuiltIn ? "starred-symbolic" : "application-x-firmware-symbolic", r.name, r.isBuiltIn ? "Built in" : r.id,
                                 r.suits(m) ? (r.isBuiltIn ? "For every model." : r.known ? "A copy that’s known to be good." : "Not one MacST has met, but it says it’s a TOS.") : "Made for other models than the \(m.title).",
                                 [Tag(r.isBuiltIn ? "Free" : "\(r.version >> 8).\(String(format: "%02X", r.version & 0xFF)) \(r.country)"), Tag("\(r.size / 1024)K")],
                                 chosen: { d.setup.rom == r.id }, fitted: { _ = d.setup; return d.fitted()?.rom == r.id }) { d.setup.rom = r.id }
                    if !r.suits(m) { c.opacity(0.6) }
                    if !r.isBuiltIn {
                        c.onContextClick { x, y in
                            contextMenu(c, x, y, [("Show in Files", { Platform.reveal(r.url) }), ("Move to Trash", {
                                do { try roms.remove(r) } catch { fail(error.localizedDescription) }
                                if d.setup.rom == r.id { d.setup.rom = "" }
                                AppSettings.shared.romsNumber += 1
                            })])
                        }
                    }
                    return c
                }
            page.child = Box(.vertical, spacing: 10) {
                Box(.horizontal, spacing: 12) {
                    heading(nil, "The operating system’s heart. EmuTOS, a free one, comes with MacST and runs a great many games and demos. For the rest add your own TOS ROMs, dumped from your machines.")
                    Button("Add ROMs…") { Windows.open(.roms) }.align(vertical: GTK_ALIGN_START)
                }
                grid(cards, columns: 3)
                Label("Drop ROM files, folders or archives here to add them.", style: "dim-label").xalign(0)
            }
        }
        page.onDropFiles { u, _, _ in Windows.open(.roms); Task { await ROMAdder.shared.add(u) }; return true }
        return page
    }

    private static func hardDiscs(_ d: Draft, _ fail: @escaping Fail) -> Widget {
        func fit(_ u: URL) {
            do {
                guard let l = try ST.command("look", ["path": u.path]) as? JSON, l["kind"] as? String == "hardDisc" else { throw STError("“\(u.lastPathComponent)” isn’t a hard disc image.") }
                guard !d.setup.hardDiscs.contains(where: { $0.path == u.path }) else { return }
                d.setup.hardDiscs.append(MachineSetup.HardDisc(path: u.path, readOnly: !FileManager.default.isWritableFile(atPath: u.path)))
            } catch { fail(error.localizedDescription) }
        }
        func about(_ h: MachineSetup.HardDisc) -> String {
            guard let i = (try? ST.command("image", ["path": h.path])) as? JSON else { return "It isn’t where it was: \(h.path)" }
            let bytes = { (v: Any?) in ByteCountFormatter.string(fromByteCount: Int64(v as? Int ?? 0), countStyle: .binary) }
            return ([bytes(i["bytes"])] + (i["partitions"] as? [JSON] ?? []).map { p in "\(p["name"] as? String ?? p["device"] as? String ?? "?") \(p["format"] as? String ?? ""), \(bytes(p["free"])) free" }).joined(separator: " · ")
        }
        let rows = Box(.vertical, spacing: 12)
        rows.track {
            let all = d.setup.hardDiscs
            rows.set {
                if all.isEmpty { StatusPage(icon: "drive-harddisk-symbolic", title: "No Hard Discs", description: "Make one, empty or with files from your computer or an archive on it, or drop an image here.").compact() }
                for (i, h) in all.enumerated() {
                    Box(.horizontal, spacing: 10) {
                        Icon("drive-harddisk-symbolic", size: 28)
                        Box(.vertical, spacing: 3) { Label(h.name, style: "heading").xalign(0).ellipsize(); Label(about(h), style: "dim-label").xalign(0).wrap() }.expand(horizontal: true)
                        CheckButton("Read only", isOn: h.readOnly) { if d.setup.hardDiscs.indices.contains(i), d.setup.hardDiscs[i].readOnly != $0 { d.setup.hardDiscs[i].readOnly = $0 } }
                        Button(icon: "go-up-symbolic") { d.setup.hardDiscs.swapAt(i, i - 1) }.style("flat").enabled(i > 0).tooltip("Earlier")
                        Button(icon: "folder-symbolic") { Platform.reveal(URL(fileURLWithPath: h.path)) }.style("flat").tooltip("Show in Files")
                        Button(icon: "media-eject-symbolic") { d.setup.hardDiscs.remove(at: i) }.style("flat").tooltip("Take it out. The file stays where it is.")
                    }.margin(14).wrapped("card").expand(vertical: false)
                }
            }
        }
        let page = Box(.vertical, spacing: 12) {
            Box(.horizontal, spacing: 8) {
                heading(nil, "Images of whole discs, or of single partitions. EmuTOS finds them by itself; Atari’s TOS needs a driver on the disc, as it always did. The first one that can be starts the machine, when there’s no floppy in.")
                Button("New…") { NewHardDisc.show(fit) }.align(vertical: GTK_ALIGN_START)
                Button("Add…") { Platform.chooseSeveral([], "Choose hard disc images") { $0.forEach(fit) } }.align(vertical: GTK_ALIGN_START)
            }
            rows
        }
        page.onDropFiles { u, _, _ in u.forEach(fit); return true }
        return page
    }
}

/// A hard disc to make, with something on it or nothing.
@MainActor
enum NewHardDisc {
    @discardableResult
    static func show(_ done: @escaping @MainActor (URL) -> Void) -> Dialog {
        var files: [URL] = [], working = false, megabytes = 32
        let sizes = [10, 20, 32, 64, 128, 256, 512]
        let create = Button("Create").style("suggested-action"), cancel = Button("Cancel"), busy = Spinner().visible(false), wrong = Label("", style: "error").wrap().visible(false)
        let name = EntryRow("Name", text: "Work"), chosen = ActionRow("Put on it", subtitle: "Files, folders, or ZIP and LHA archives to unpack onto it")
        func took(_ u: [URL]) { files += u.filter { !files.contains($0) }; chosen.subtitle = files.map(\.lastPathComponent).joined(separator: ", ") }
        chosen.suffix(Button("Files…") { Platform.chooseSeveral([], "Choose files or archives", took) }.align(vertical: GTK_ALIGN_CENTER))
            .suffix(Button("Folder…") { FileDialogs.chooseFolder(title: "Choose a folder") { if let u = $0 { took([u]) } } }.align(vertical: GTK_ALIGN_CENTER))
        let page = PreferencesPage {
            PreferencesGroup {
                name
                ComboRow("Size", items: sizes.map { "\($0) MB" }, selected: 2) { megabytes = sizes[$0] }
                chosen
            }
            PreferencesGroup { wrong }
        }
        let d = Dialog(title: "New Hard Disc", content: ToolbarView(content: page).top(HeaderBar().showsWindowButtons(start: false, end: false).start(cancel).end(create).end(busy)), width: 500)
        cancel.onClicked { d.close() }
        create.onClicked {
            let plain = name.text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "[/:]", with: "-", options: .regularExpression)
            guard !plain.isEmpty, !working else { return }
            var u = AppSettings.hardDiscFolder.appendingPathComponent("\(plain).hd"), n = 2
            while FileManager.default.fileExists(atPath: u.path) { u = AppSettings.hardDiscFolder.appendingPathComponent("\(plain) \(n).hd"); n += 1 }
            let a = STKit.Box<JSON>(["path": u.path, "label": plain, "megabytes": megabytes, "files": files.map(\.path)]), to = u
            working = true
            (busy.isVisible, create.isEnabled) = (true, false)
            Task { @MainActor in
                let r = await Task.detached { () -> String? in do { try ST.command("new_hard_disc", a.value); return nil } catch { return error.localizedDescription } }.value
                working = false
                (busy.isVisible, create.isEnabled) = (false, true)
                if let r { wrong.text = r; wrong.isVisible = true } else { done(to); d.close() }
            }
        }
        d.defaultWidget(create)
        d.present(over: Ask.parent)
        return d
    }
}
