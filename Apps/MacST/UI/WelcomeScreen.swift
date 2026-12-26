import STKit
import SwiftUI

/// The first thing MacST shows (unless Settings says otherwise): its
/// three parts, the ST, the Game Library and the debugger, and things
/// worth trying. (After MacST’s sisters’.)
struct WelcomeScreen: View {
    static let title = "Welcome to MacST"
    @AppStorage(LaunchScreen.key, store: AppSettings.store) private var launch = LaunchScreen.preference
    @State private var library = GameLibrary.shared
    @State private var unseen = WhatsNew.unseen

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            hero
            HStack(alignment: .top, spacing: 18) { consoleCard; gamesCard; debugCard }
                .fixedSize(horizontal: false, vertical: true)
            explore
            footer
        }
        .padding(.horizontal, 36).padding(.top, 30).padding(.bottom, 22)
        .frame(width: 1060)
        .background(HomeBackground())
        .preferredColorScheme(.dark)
        .dropDestination(for: URL.self) { urls, _ in
            guard let u = urls.first(where: Machine.canOpen) else { return false }
            go { Machine.shared.open(u) }
            return true
        }
    }

    private func go(_ action: () -> Void) {
        action()
        Windows.dismiss?(id: Windows.ID.welcome.rawValue)
    }

    // MARK: Hero

    private var hero: some View {
        HStack(alignment: .center, spacing: 32) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Welcome to").font(.title2.weight(.medium)).foregroundStyle(.secondary)
                Text("MacST")
                    .font(.system(size: 64, weight: .heavy, design: .rounded))
                    .foregroundStyle(LinearGradient(colors: [.white, Color(white: 0.78)], startPoint: .top, endPoint: .bottom))
                Text("Every ST from the 520 to the Mega STE, on your Mac. Put a disc in, or take the whole machine apart while it runs.")
                    .font(.title3).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 470, alignment: .leading)
                Rainbow().frame(width: 210, height: 7).padding(.top, 4)
            }
            Spacer(minLength: 0)
            LiveScreen().frame(width: 384, height: 286)
        }
    }

    // MARK: The three parts

    private var consoleCard: some View {
        WelcomeCard(colour: .red, symbol: "keyboard", title: "The ST",
                    blurb: "Its chips, clock for clock. A 520ST with a floppy drive, or a Mega STE with a hard disc and the paper-white monitor: yours to configure. Rewind when it goes wrong.") {
            FloppyArt()
        } actions: {
            if let g = library.recent.first {
                Button { go { Machine.shared.open(g.url) } } label: {
                    Label("Play \(g.title)", systemImage: "play.fill").lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
                .help("What you played last, from the start")
            }
            Button { let m = Machine.shared; m.openFile(); if m.isOn { go {} } } label: { Label("Open a Disc or Program…", systemImage: "opticaldisc").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
                .help("ST, MSA, STX, DIM, ZIP or LHA, a hard disc, an ST program, or 68000 source")
            Button { Windows.open(.roms) } label: { Label("Add ROMs…", systemImage: "memorychip").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
                .help("Add TOS ROMs you own: files, folders or archives")
            Button { go { Windows.open(.console) } } label: { Label("Switch On", systemImage: "power").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.red).controlSize(.large)
                .help("With nothing in the drive")
        }
    }

    private var gamesCard: some View {
        WelcomeCard(colour: .green, symbol: "books.vertical", title: "Game Library",
                    blurb: "Drag in your discs, or a whole folder of them, and they’re sorted, named and ready, each on the machine it wants. With new programs to try, and a Top 25 to look out in the loft.") {
            CoverFan()
        } actions: {
            Button { go { Windows.open(.library) } } label: { Label("Browse Games", systemImage: "gamecontroller").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.green).controlSize(.large)
        }
    }

    private var debugCard: some View {
        WelcomeCard(colour: .blue, symbol: "ladybug", title: "The Debugger",
                    blurb: "Step forwards, or backwards, through 68000. Watch memory, hide a bitplane, silence a voice, and see what was changed on every line of the picture.") {
            CodeArt()
        } actions: {
            Button { go { Windows.open(.console); Windows.open(.chips) } } label: { Label("Look at the Chips", systemImage: "cpu").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered).controlSize(.large)
            Button { go { Windows.open(.console); Windows.open(.debugger) } } label: { Label("Open the Debugger", systemImage: "hammer").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).tint(.blue).controlSize(.large)
        }
    }

    // MARK: Explore

    private var explore: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Things to Try").font(.headline).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                ExploreTile(symbol: "brain", colour: .purple, title: "Let an AI drive", detail: "Connect an agent with MCP") { Windows.open(.agentSetup) }
                ExploreTile(symbol: "sparkles.tv", colour: .orange, title: "Rasters", detail: "What it can do, pushed") { if let u = Included.all[0].url { go { Machine.shared.open(u) } } }
                ExploreTile(symbol: "memorychip", colour: .green, title: "Build your own ST", detail: "Seven models, and what goes in them") { Windows.open(.configure) }
                ExploreTile(symbol: "gift", colour: .blue, title: "What’s new in \(WhatsNew.version)", detail: "Everything in this version", badge: unseen ? "New" : nil) {
                    unseen = false
                    Windows.open(.whatsNew)
                }
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Text("When MacST opens, show").foregroundStyle(.secondary)
            Picker("When MacST opens, show", selection: $launch) { ForEach(LaunchScreen.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            Spacer()
            Text("Window ▸ Welcome to MacST brings this back.").font(.callout).foregroundStyle(.tertiary)
        }
    }
}

// MARK: - Pieces

private struct WelcomeCard<Art: View, Actions: View>: View {
    let colour: Color
    let symbol: String
    var fallback: String?
    let title: String
    let blurb: String
    @ViewBuilder var art: Art
    @ViewBuilder var actions: Actions
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            art.frame(height: 132).frame(maxWidth: .infinity).clipShape(RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 8) {
                Image(systemName: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) == nil ? fallback ?? "square" : symbol).foregroundStyle(colour)
                Text(title).font(.title2.weight(.bold))
            }
            Text(blurb).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            VStack(spacing: 8) { actions }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background { RoundedRectangle(cornerRadius: 18).fill(.white.opacity(hovering ? 0.085 : 0.055)) }
        .overlay {
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(LinearGradient(colors: [colour.opacity(hovering ? 0.9 : 0.45), .white.opacity(0.06)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
        }
        .shadow(color: colour.opacity(hovering ? 0.35 : 0), radius: 22)
        .scaleEffect(hovering ? 1.012 : 1)
        .animation(.snappy(duration: 0.2), value: hovering)
        .onHover { hovering = $0 }
    }
}

private struct ExploreTile: View {
    let symbol: String, colour: Color, title: String, detail: String
    var badge: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.title2).foregroundStyle(colour).frame(width: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.callout.weight(.semibold)).lineLimit(1)
                    Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                if let badge { Text(badge).font(.caption.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 3).background(colour, in: Capsule()) }
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .background(.white.opacity(hovering ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(colour.opacity(hovering ? 0.7 : 0), lineWidth: 1.5) }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.snappy(duration: 0.15), value: hovering)
    }
}

private struct HomeBackground: View {
    var body: some View {
        ZStack {
            Color(red: 0.05, green: 0.055, blue: 0.08)
            RadialGradient(colors: [Color.red.opacity(0.2), .clear], center: UnitPoint(x: 0.05, y: 0), startRadius: 0, endRadius: 520)
            RadialGradient(colors: [Color.green.opacity(0.11), .clear], center: UnitPoint(x: 1, y: 0.15), startRadius: 0, endRadius: 560)
            RadialGradient(colors: [Color.blue.opacity(0.14), .clear], center: UnitPoint(x: 0.5, y: 1.1), startRadius: 0, endRadius: 600)
        }
        .ignoresSafeArea()
    }
}

/// A stripe of colours, as timer B would do it.
struct Rainbow: View {
    var body: some View {
        LinearGradient(colors: [.red, .orange, .yellow, .green, .blue, .purple], startPoint: .leading, endPoint: .trailing).clipShape(Capsule()).accessibilityHidden(true)
    }
}

private struct FloppyArt: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.blue.opacity(0.42), Color.red.opacity(0.16)], startPoint: .topLeading, endPoint: .bottomTrailing)
            FloppyDisc(label: "Workshop", colour: .orange).frame(width: 124, height: 128).rotationEffect(.degrees(-13)).offset(x: -78, y: 24)
            FloppyDisc(label: "Game 1", colour: .cyan).frame(width: 124, height: 128).rotationEffect(.degrees(10)).offset(x: 78, y: 26)
            FloppyDisc(label: "Demos", colour: .pink).frame(width: 128, height: 132).offset(y: 14)
        }.accessibilityHidden(true)
    }
}
/// A 3½-inch disc, from the front.
struct FloppyDisc: View {
    let label: String, colour: Color
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: w * 0.04).fill(LinearGradient(colors: [Color(red: 0.2, green: 0.24, blue: 0.4), Color(red: 0.1, green: 0.12, blue: 0.22)], startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 2).fill(LinearGradient(colors: [Color(white: 0.82), Color(white: 0.58), Color(white: 0.78)], startPoint: .leading, endPoint: .trailing)).frame(width: w * 0.56, height: h * 0.33)
                    .overlay(alignment: .trailing) { RoundedRectangle(cornerRadius: 1).fill(Color(white: 0.16)).frame(width: w * 0.13, height: h * 0.23).padding(.trailing, w * 0.08) }
                VStack(spacing: h * 0.035) {
                    RoundedRectangle(cornerRadius: 2).fill(colour.gradient).frame(height: h * 0.12).overlay { Text(label).font(.system(size: w * 0.085, weight: .bold)).foregroundStyle(.black.opacity(0.75)) }
                    ForEach(0..<3) { _ in Rectangle().fill(.black.opacity(0.13)).frame(height: 1).padding(.horizontal, w * 0.05) }
                    Spacer(minLength: 0)
                }
                .frame(width: w * 0.78, height: h * 0.5).background(Color(white: 0.95), in: RoundedRectangle(cornerRadius: 2)).padding(.top, h * 0.45)
            }.shadow(color: .black.opacity(0.45), radius: 6, y: 3)
        }
    }
}

/// Some covers, fanned out: the user's own, or the Classics'.
private struct CoverFan: View {
    @State private var library = GameLibrary.shared
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.green.opacity(0.32), Color.teal.opacity(0.05)], startPoint: .topLeading, endPoint: .bottomTrailing)
            let mine = library.games.filter { library.cover($0) != nil }.prefix(5)
            ForEach(0..<5) { i in
                let place = Double(i) - 2
                Group {
                    if mine.count >= 5 { CoverView(game: mine[i]) } else { DrawnCover(classic: Classic.all[[7, 3, 0, 11, 14][i]]) }
                }
                .frame(width: 80, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
                .rotationEffect(.degrees(place * 9), anchor: .bottom)
                .offset(x: place * 42, y: abs(place) * 7 + 6)
                .zIndex(-abs(place))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Code scrolling past a breakpoint.
private struct CodeArt: View {
    static let code = ["move.l  #vbl,$70.w", "move.b  #1,$fffffa21.w", "move.b  #8,$fffffa1b.w", "moveq   #7,d7", "bsr     draw", "cmp.w   ticks,d0", "beq.s   .wait", "move.l  (a0)+,$ffff8240.w", "bclr    #0,$fffffa0f.w", "dbra    d7,.next", "movem.l (sp)+,d0-a6", "rte"]
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.8)) { c in
            let n = Int(c.date.timeIntervalSinceReferenceDate / 0.8)
            ZStack(alignment: .leading) {
                LinearGradient(colors: [Color.blue.opacity(0.36), Color.teal.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(0..<7) { row in
                        let i = (n + row) % Self.code.count
                        HStack(spacing: 8) {
                            Circle().fill(i == 5 ? Color.red : .clear).frame(width: 8, height: 8)
                            Text(String(format: "%06X", 0x21A40 + i * 4)).foregroundStyle(.white.opacity(0.35))
                            Text(Self.code[i]).foregroundStyle(row == 3 ? Color.white : .white.opacity(0.85))
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .background(row == 3 ? Color.blue : .clear)
                    }
                }
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
            }
        }
        .accessibilityHidden(true)
    }
}

/// An ST, really running: the demo that comes with MacST, on a monitor.
struct LiveScreen: View {
    @State private var host: EmulatorHost?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 50)) { _ in
            if let i = host?.published.picture.image() {
                Image(decorative: i, scale: 1).resizable().interpolation(.medium)
            } else { Color.black }
        }
        .overlay {
            Canvas { g, size in
                var y = 0.0
                while y < size.height { g.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 0.7)), with: .color(.black.opacity(0.28))); y += 2 }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12), lineWidth: 1) }
        .padding(11)
        .background(RoundedRectangle(cornerRadius: 19).fill(LinearGradient(colors: [Color(white: 0.3), Color(white: 0.17)], startPoint: .top, endPoint: .bottom)).shadow(color: .black.opacity(0.6), radius: 18, y: 8))
        .shadow(color: .red.opacity(0.22), radius: 30)
        .accessibilityElement()
        .accessibilityLabel("An ST running a demo with colour bars and a scrolling message")
        .onAppear {
            guard host == nil, let u = Included.all[0].url, let c = try? ST(machine: MachineSetup(["rom": "emutos"]).description(roms: AppSettings.roms)) else { return }
            _ = try? c.command("options", ["rewind": false])
            _ = try? c.command("open", ["path": u.path])
            let h = EmulatorHost(st: c, sound: false)
            host = h
            Task {
                // Quickly past the system starting, to the demo.
                h.isUnlimited = true
                while h.published.now < UInt64(9.5 * h.published.hz) || h.published.hz < 1000 { try? await Task.sleep(for: .milliseconds(50)) }
                h.isUnlimited = false
            }
        }
        .onDisappear { host?.shutDown(); host = nil }
    }
}

/// What MacST shows when it opens.
enum LaunchScreen: String, CaseIterable, Identifiable {
    case welcome, console, library
    var id: String { rawValue }
    static let key = "launchScreen"
    var title: String {
        switch self {
        case .welcome: "The Welcome Screen"
        case .console: "The ST"
        case .library: "The Game Library"
        }
    }
    static var preference: LaunchScreen { AppSettings.store.string(forKey: key).flatMap(LaunchScreen.init) ?? .welcome }
    nonisolated static let atLaunch: LaunchScreen = AppSettings.store.string(forKey: key).flatMap(LaunchScreen.init) ?? .welcome
}

/// With the welcome screen as the opening screen, MacST's a place to
/// come back to: closing the last other window brings it back, and closing
/// that quits.
@MainActor
enum WelcomeReturn {
    static func start() {
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: nil, queue: .main) { note in
            let title = (note.object as? NSWindow)?.title
            MainActor.assumeIsolated {
                guard LaunchScreen.preference == .welcome, !AppSettings.isSelfTest else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard !NSApp.windows.contains(where: { $0.isVisible && !($0 is NSPanel) && $0.styleMask.contains(.titled) }) else { return }
                    if title == WelcomeScreen.title { NSApp.terminate(nil) } else { Windows.open(.welcome) }
                }
            }
        }
    }
}
