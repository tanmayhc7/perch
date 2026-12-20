import AppKit
import LedgerKit
import SwiftUI

/// Renders the notch in its main states from sample data, for the README and design reviews.
/// `Perch --snapshot <dir>`; needs no permissions and touches no real data.
@MainActor
enum Snapshots {
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // Glass shows the desktop behind the window, which an image snapshot can't capture.
        for theme in Theme.allCases where !theme.followsWallpaper {
            shot(dir, "expanded-\(theme.rawValue)", theme: theme) { env in env.state.mode = .expanded }
        }
        shot(dir, "collapsed-responding", theme: .ember, height: 120) { env in
            env.timer.start(minutes: 25, label: "Focus")
        }
        shot(dir, "toast-budget", theme: .ember, height: 130) { env in
            env.state.toast = Toast(symbol: "gauge.with.dots.needle.67percent", tint: .warning, title: "80% of your Claude budget used",
                                    subtitle: "4M in 5h · 1M left")
        }
        shot(dir, "toast-update", theme: .ember, height: 130) { env in
            env.state.toast = Toast(symbol: "arrow.down.circle.fill", title: "Perch 0.5.0 is available", subtitle: "You have 0.4.0", actionTitle: "Update", action: {})
        }
        shot(dir, "drag-hint", theme: .ember, height: 130) { env in env.state.dragHint = true }
        shot(dir, "drop", theme: .ember) { env in
            env.state.mode = .expanded
            env.state.dropMode = true
        }
        shot(dir, "answer", theme: .ember) { env in
            env.state.mode = .expanded
            env.prompt.asked = "What's the zsh one-liner to find files over 100MB?"
            env.prompt.answer = "Use `find` with a size filter:\n\n`find . -type f -size +100M -exec ls -lh {} +`\n\nAdd `2>/dev/null` to hide permission errors."
            env.prompt.phase = .done
            env.prompt.costUSD = 0.0012
        }
        shot(dir, "shelf", theme: .ember) { env in
            env.state.mode = .expanded
            env.shelf.add([URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
                           URL(fileURLWithPath: "/Library/Desktop Pictures"),
                           URL(fileURLWithPath: "/etc/hosts")])
        }
        shot(dir, "music", theme: .ember) { env in
            env.state.mode = .expanded
            env.media.selectedID = "music"
        }
        shot(dir, "focus-music", theme: .ember) { env in
            env.state.mode = .expanded
            env.timer.start(minutes: 25, label: "Focus")
            env.music.preview(.youtube(id: "sample", title: "Rainy café jazz · 3 hours of focus music"),
                              artwork: sampleArtwork(colors: [NSColor(red: 0.85, green: 0.45, blue: 0.25, alpha: 1), NSColor(red: 0.30, green: 0.12, blue: 0.35, alpha: 1)]))
            env.media.selectedID = FocusMusic.pageID
        }
        func nestShot(_ name: String, _ on: [Widget], slide: Int) {
            shot(dir, name, theme: .ember) { env in
                env.state.mode = .expanded
                env.settings.enabledWidgets = Set(Widget.allCases.map(\.rawValue))
                env.settings.scratchpad = "• reply to Mira about the roadmap\n• book the 4pm room\n• ship 0.4.1"
                env.widgets.clipboard.loadSample(); env.widgets.github.loadSample(); env.widgets.system.loadSample()
                env.widgets.weather.loadSample(); env.widgets.controls.loadSample()
                env.state.slide = .nest(slide)
            }
        }
        nestShot("nest-1", [], slide: 0)
        nestShot("nest-2", [], slide: 1)
        nestShot("nest-3", [], slide: 2)
        do {
            let env = sampleEnv(theme: .ember)
            env.claude.stats.budget = LedgerBudget(tokens: 5_000_000, usd: 20, windowHours: 24)
            let tile = Tile { BudgetPage() }.frame(width: 300, height: 154).notchEnvironment(env).environment(\.snapshotMode, true)
                .padding(20).background(Color(red: 0.07, green: 0.06, blue: 0.08))
            let r = ImageRenderer(content: tile)
            r.scale = 3
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("budget.png"))
            }
        }
        do {
            // The first tile with Codex chosen as the usage meter.
            let env = sampleEnv(theme: .ember)
            env.settings.usageSource = .codex
            let tile = CodexTile().frame(width: 300, height: 154).notchEnvironment(env).environment(\.snapshotMode, true)
                .padding(20).background(Color(red: 0.07, green: 0.06, blue: 0.08))
            let r = ImageRenderer(content: tile)
            r.scale = 3
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("codex.png"))
            }
        }
        do {
            let env = sampleEnv(theme: .ember)
            let tile = CaptureTile().frame(width: 162, height: 72).notchEnvironment(env).environment(\.snapshotMode, true)
                .padding(20).background(Color(red: 0.07, green: 0.06, blue: 0.08))
            let r = ImageRenderer(content: tile)
            r.scale = 3
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("capture.png"))
            }
        }
        for wp in SampleWallpaper.all {
            let img = wp.image()
            AutoPalette.shared.set(from: img)
            shot(dir, "auto-\(wp.name)", theme: .auto, background: img) { env in env.state.mode = .expanded }
        }
        print("Wrote snapshots to \(dir.path)")
    }

    /// Just the notch on a transparent background at 3x, one PNG per state, for compositing
    /// into videos. `Perch --snapshot-bare <dir>`.
    static func renderBare(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let states: [(String, Theme, (AppEnvironment) -> Void)] = [
            ("idle", .ember, { env in env.claude.stats = ClaudeStats(); env.calendar.next = nil }),
            ("responding", .ember, { env in env.calendar.next = nil }),
            ("toast-budget", .ember, { env in
                env.calendar.next = nil
                env.state.toast = Toast(symbol: "gauge.with.dots.needle.67percent", tint: .warning, title: "80% of your Claude budget used",
                                        subtitle: "4M in 5h · 1M left")
            }),
            ("drag-hint", .ember, { env in env.claude.stats = ClaudeStats(); env.calendar.next = nil; env.state.dragHint = true }),
            ("expanded", .ember, { env in env.state.mode = .expanded }),
            ("expanded-aurora", .aurora, { env in env.state.mode = .expanded }),
            ("expanded-graphite", .graphite, { env in env.state.mode = .expanded }),
            ("typed", .ember, { env in env.state.mode = .expanded; env.prompt.text = "What's the zsh one-liner to find files over 100MB?" }),
            ("answer", .ember, { env in
                env.state.mode = .expanded
                env.prompt.asked = "What's the zsh one-liner to find files over 100MB?"
                env.prompt.answer = "Use `find` with a size filter:\n\n`find . -type f -size +100M -exec ls -lh {} +`\n\nAdd `2>/dev/null` to hide permission errors."
                env.prompt.phase = .done
                env.prompt.costUSD = 0.0012
            }),
            ("drop", .ember, { env in env.state.mode = .expanded; env.state.dropMode = true }),
            ("expanded-music", .ember, { env in env.state.mode = .expanded; env.media.selectedID = "music" }),
            ("shelf", .ember, { env in
                env.state.mode = .expanded
                env.shelf.add([URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"),
                               URL(fileURLWithPath: "/Library/Desktop Pictures"), URL(fileURLWithPath: "/etc/hosts")])
            }),
            // The Nest, one slide at a time, with every widget on.
            ("nest-1", .ember, { env in nestSlide(env, 0) }),
            ("nest-2", .ember, { env in nestSlide(env, 1) }),
            ("nest-3", .ember, { env in nestSlide(env, 2) }),
            ("toast-update", .ember, { env in
                env.calendar.next = nil
                env.state.toast = Toast(symbol: "arrow.down.circle.fill", title: "Perch 0.5.0 is available", subtitle: "You have 0.4.0",
                                        actionTitle: "Update", action: {})
            }),
            // A focus timer starts and its music takes over the music tile.
            ("focus-start", .ember, { env in focusMusic(env); env.media.selectedID = "spotify" }),
            ("focus-music", .ember, { env in focusMusic(env); env.media.selectedID = FocusMusic.pageID }),
            // Codex chosen as the usage meter.
            ("expanded-codex", .ember, { env in env.state.mode = .expanded; env.settings.usageSource = .codex }),
            // The Claude tile turned to its budget page.
            ("expanded-budget", .ember, { env in
                env.state.mode = .expanded
                env.state.claudePage = "budget"
                env.claude.stats.budget = LedgerBudget(tokens: 5_000_000, usd: 20, windowHours: 24)
            }),
            // The second slide: today's calendar beside the quick links.
            ("nest", .ember, { env in
                env.state.mode = .expanded
                env.state.slide = .nest(0)
                env.settings.enabledWidgets = [Widget.calendar.rawValue, Widget.links.rawValue]
                env.settings.quickLinks = QuickLink.starters
            }),
        ]
        func nestSlide(_ env: AppEnvironment, _ i: Int) {
            env.state.mode = .expanded
            env.settings.enabledWidgets = Set(Widget.allCases.map(\.rawValue))
            env.settings.scratchpad = "• reply to Mira about the roadmap\n• book the 4pm room\n• ship 0.5.1"
            env.widgets.clipboard.loadSample(); env.widgets.github.loadSample(); env.widgets.system.loadSample()
            env.widgets.weather.loadSample(); env.widgets.controls.loadSample()
            env.state.slide = .nest(i)
        }
        func focusMusic(_ env: AppEnvironment) {
            env.state.mode = .expanded
            env.timer.start(minutes: 25, label: "Focus")
            env.spotify.playing = false
            env.music.preview(.youtube(id: "sample", title: "Rainy café jazz · 3 hours of focus music"),
                              artwork: sampleArtwork(colors: [NSColor(red: 0.85, green: 0.45, blue: 0.25, alpha: 1),
                                                              NSColor(red: 0.30, green: 0.12, blue: 0.35, alpha: 1)]))
        }
        func bare(_ name: String, _ theme: Theme, _ setup: (AppEnvironment) -> Void) {
            let env = sampleEnv(theme: theme)
            setup(env)
            let view = NotchRootView().notchEnvironment(env).environment(\.snapshotMode, true).frame(width: 820, height: 330)
            let r = ImageRenderer(content: view)
            r.scale = 3
            guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: dir.appendingPathComponent("\(name).png"))
        }
        for (name, theme, setup) in states { bare(name, theme, setup) }
        // Auto theme: each sample wallpaper (saved alongside, for the video's background) and the notch it colours.
        for wp in SampleWallpaper.all {
            let img = wp.image()
            if let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("wall-\(wp.name).png"))
            }
            AutoPalette.shared.set(from: img)
            bare("auto-\(wp.name)", .auto) { env in env.state.mode = .expanded }
            // Glass: the snapshot can't see behind the window, so the video draws the blur behind this.
            // Quiet (not responding): the response glow would shine through the glass and tint it.
            bare("glass-\(wp.name)", .glass) { env in
                env.state.mode = .expanded
                env.claude.stats.sessions = env.claude.stats.sessions.map { var x = $0; if x.state == .responding { x.state = .active }; return x }
            }
        }
        print("Wrote bare snapshots to \(dir.path)")
    }

    private static func sampleEnv(theme: Theme) -> AppEnvironment {
        let settings = AppSettings(persist: false)
        settings.theme = theme
        let state = NotchState(geometry: NotchGeometry(width: 185, height: 32, hasNotch: true, midX: 0, top: 0))
        let env = AppEnvironment(state: state, settings: settings, claude: ClaudeModel(), codex: CodexModel(), media: MediaHub(players: [PlayerModel(source: .spotify), PlayerModel(source: .music)], persist: false),
                                 shelf: ShelfModel(), calendar: CalendarModel(defaults: UserDefaults(suiteName: "perch.snapshots")!), timer: FocusTimer(), prompt: PromptModel(), focus: FocusLink(defaults: UserDefaults(suiteName: "perch.snapshots")!),
                                 music: FocusMusic(defaults: UserDefaults(suiteName: "perch.snapshots")!), updater: Updater(), widgets: WidgetHub(defaults: UserDefaults(suiteName: "perch.snapshots")!), capture: ScreenCapture())
        let now = Date()
        func req(_ minsAgo: Double, _ counted: Double) -> LedgerRequest {
            LedgerRequest(ts: now.addingTimeInterval(-minsAgo * 60), input: 0, output: 0, cacheRead: 0, cacheWrite: 0, usd: counted / 220_000, counted: counted)
        }
        let a = LedgerSession(id: "a", cwd: "/Users/me/code/token-meter", updatedAt: now, streaming: 3_400,
                              reqs: (0..<40).map { req(Double($0) * 0.7, Double(12_000 + ($0 * 3_700) % 21_000)) })
        let b = LedgerSession(id: "b", cwd: "/Users/me/code/perch", updatedAt: now.addingTimeInterval(-30), streaming: 0,
                              reqs: (0..<30).map { req(Double($0) * 4 + 3, 26_000) })
        let c = LedgerSession(id: "c", cwd: "/Users/me/code/website", updatedAt: now.addingTimeInterval(-3600), streaming: 0,
                              reqs: (0..<20).map { req(Double($0) * 6 + 120, 30_000) })
        env.claude.loaded = true
        env.codex.loaded = true
        var codex = CodexUsage()
        codex.found = true
        codex.primary = CodexLimit(usedPercent: 38, windowMinutes: 300, resetsAt: now.addingTimeInterval(2 * 3600 + 10 * 60))
        codex.secondary = CodexLimit(usedPercent: 61, windowMinutes: 10080, resetsAt: now.addingTimeInterval(3 * 86_400))
        codex.plan = "plus"
        codex.limitsAt = now
        codex.todayTokens = 2_340_000
        codex.windowTokens = 912_000
        codex.model = "gpt-6.2"
        codex.working = true
        env.codex.usage = codex
        env.spotify.loaded = true
        env.claude.stats = ClaudeStats.compute(sessions: [a, b, c], budget: LedgerBudget(tokens: 5_000_000), now: now)
        env.claude.stats.model = "claude-sonnet-5-5"
        env.spotify.installed = true
        env.spotify.running = true
        env.spotify.playing = true
        env.spotify.title = "Midnight Static"
        env.spotify.artist = "The Paper Satellites"
        env.spotify.duration = 214
        env.spotify.positionAtRead = 83
        env.spotify.positionAt = now
        env.spotify.artwork = sampleArtwork()
        let music = env.media.players[1]
        music.loaded = true
        music.installed = true
        music.running = true
        music.playing = true
        music.title = "Golden Hour"
        music.artist = "Neon Harbor"
        music.duration = 187
        music.positionAtRead = 41
        music.positionAt = now
        music.artwork = sampleArtwork(colors: [NSColor(red: 0.20, green: 0.75, blue: 0.70, alpha: 1), NSColor(red: 0.10, green: 0.20, blue: 0.55, alpha: 1)])
        env.media.selectedID = "spotify"
        env.calendar.access = .fullAccess
        env.calendar.next = .init(title: "Design review", start: now.addingTimeInterval(7 * 60 + 20), end: now.addingTimeInterval(40 * 60),
                                  joinURL: URL(string: "https://meet.google.com/abc-defg-hij"), color: .systemPurple)
        func at(_ h: Double) -> Date { now.addingTimeInterval(h * 3600) }
        env.calendar.today = [
            .init(id: "a", title: "Mira's birthday", start: at(-9), end: at(15), allDay: true, color: .systemPink, calendar: "Home"),
            .init(id: "b", title: "Standup", start: at(-2.5), end: at(-2.25), allDay: false, color: .systemBlue, calendar: "Work"),
            .init(id: "c", title: "Roadmap sync", start: at(-0.3), end: at(0.2), allDay: false, color: .systemOrange, calendar: "Work",
                  joinURL: URL(string: "https://meet.google.com/abc-defg-hij")),
            .init(id: "d", title: "Design review", start: at(0.4), end: at(0.9), allDay: false, color: .systemPurple, calendar: "Work",
                  joinURL: URL(string: "https://meet.google.com/abc-defg-hij")),
            .init(id: "e", title: "Gym", start: at(3), end: at(4), allDay: false, color: .systemGreen, calendar: "Home"),
        ]
        return env
    }

    private static func shot(_ dir: URL, _ name: String, theme: Theme, height: CGFloat = 390, background: NSImage? = nil,
                             setup: (AppEnvironment) -> Void) {
        let env = sampleEnv(theme: theme)
        setup(env)
        let width: CGFloat = 900
        let view = ZStack(alignment: .top) {
            if let background {
                Image(nsImage: background).resizable().scaledToFill().frame(width: width, height: height, alignment: .top).clipped()
            } else {
                Wallpaper(theme: theme)
            }
            MenuBarStrip(height: env.state.geometry.height)
            NotchRootView().notchEnvironment(env).environment(\.snapshotMode, true).frame(width: 820, height: height - 4)
        }
        .frame(width: width, height: height)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { print("render failed: \(name)"); return }
        try? png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    static func sampleArtwork(colors: [NSColor] = [NSColor(red: 0.98, green: 0.42, blue: 0.30, alpha: 1),
                                                   NSColor(red: 0.30, green: 0.18, blue: 0.62, alpha: 1)]) -> NSImage {
        let size = NSSize(width: 300, height: 300)
        return NSImage(size: size, flipped: false) { r in
            NSGradient(colors: colors)?
                .draw(in: r, angle: -55)
            NSColor.white.withAlphaComponent(0.85).setFill()
            NSBezierPath(ovalIn: NSRect(x: 95, y: 95, width: 110, height: 110)).fill()
            NSColor(red: 0.18, green: 0.10, blue: 0.30, alpha: 1).setFill()
            NSBezierPath(ovalIn: NSRect(x: 135, y: 135, width: 30, height: 30)).fill()
            return true
        }
    }
}

/// Drawn wallpapers for showing the Auto theme (no photos to license).
struct SampleWallpaper {
    var name: String
    var sky: [NSColor]
    var sun: NSColor?
    var hills: [NSColor]

    static let all = [
        SampleWallpaper(name: "sunset", sky: [rgb(0.99, 0.62, 0.28), rgb(0.93, 0.33, 0.42), rgb(0.36, 0.16, 0.42)],
                        sun: rgb(1, 0.86, 0.55), hills: [rgb(0.30, 0.10, 0.30), rgb(0.16, 0.06, 0.20)]),
        SampleWallpaper(name: "ocean", sky: [rgb(0.36, 0.86, 0.90), rgb(0.12, 0.52, 0.80), rgb(0.05, 0.16, 0.42)],
                        sun: nil, hills: [rgb(0.04, 0.30, 0.52), rgb(0.02, 0.14, 0.30)]),
        SampleWallpaper(name: "forest", sky: [rgb(0.72, 0.92, 0.52), rgb(0.26, 0.66, 0.40), rgb(0.07, 0.26, 0.20)],
                        sun: rgb(0.96, 1, 0.80), hills: [rgb(0.08, 0.36, 0.22), rgb(0.03, 0.18, 0.12)]),
    ]

    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor { NSColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    /// 1920x1080: a sky gradient (top colour first), an optional sun, two rolling hills.
    func image() -> NSImage {
        NSImage(size: NSSize(width: 1920, height: 1080), flipped: true) { r in
            NSGradient(colors: sky)?.draw(in: r, angle: 90)
            if let sun {
                sun.withAlphaComponent(0.9).setFill()
                NSBezierPath(ovalIn: NSRect(x: 1180, y: 520, width: 260, height: 260)).fill()
            }
            for (i, c) in hills.enumerated() {
                let p = NSBezierPath()
                let base = 760 + CGFloat(i) * 110
                p.move(to: NSPoint(x: 0, y: 1080))
                p.line(to: NSPoint(x: 0, y: base))
                p.curve(to: NSPoint(x: 1920, y: base - 40), controlPoint1: NSPoint(x: 640, y: base - 190 + CGFloat(i) * 60),
                        controlPoint2: NSPoint(x: 1280, y: base + 120 - CGFloat(i) * 90))
                p.line(to: NSPoint(x: 1920, y: 1080))
                p.close()
                c.setFill()
                p.fill()
            }
            return true
        }
    }
}

private struct Wallpaper: View {
    var theme: Theme
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.10, green: 0.12, blue: 0.20), Color(red: 0.24, green: 0.20, blue: 0.32)],
                           startPoint: .top, endPoint: .bottom)
            RadialGradient(colors: [theme.accent2.opacity(0.35), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 600)
            RadialGradient(colors: [Color.blue.opacity(0.25), .clear], center: .bottomLeading, startRadius: 0, endRadius: 500)
        }
    }
}

private struct MenuBarStrip: View {
    var height: CGFloat
    var body: some View {
        HStack(spacing: 18) {
            Image(systemName: "apple.logo").font(.system(size: 13))
            Text("Finder").fontWeight(.bold)
            Text("File"); Text("Edit"); Text("View")
            Spacer()
            Image(systemName: "wifi"); Image(systemName: "battery.75percent")
            Text("Sat 9:41")
        }
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 16)
        .frame(height: height)
        .background(.black.opacity(0.18))
    }
}

/// The app icon: the spark on a black squircle with an ember halo. `Perch --icon <dir.iconset>`.
@MainActor
enum IconRenderer {
    static func render(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
            for s in scales {
                let view = AppIcon().frame(width: 1024, height: 1024)
                let r = ImageRenderer(content: view)
                r.scale = CGFloat(pt * s) / 1024
                guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { continue }
                let name = s == 1 ? "icon_\(pt)x\(pt).png" : "icon_\(pt)x\(pt)@2x.png"
                try? png.write(to: dir.appendingPathComponent(name))
            }
        }
    }
}

private struct AppIcon: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .fill(LinearGradient(colors: [Color(white: 0.13), .black], startPoint: .top, endPoint: .bottom))
                .frame(width: 824, height: 824)
            // A notch along the top edge.
            NotchShape(shoulder: 22, bottom: 46)
                .fill(.black)
                .frame(width: 380, height: 92)
                .offset(y: -366)
            SparkShape()
                .fill(Theme.ember.gradient)
                .frame(width: 380, height: 380)
                .blur(radius: 60)
                .opacity(0.7)
            SparkShape()
                .fill(LinearGradient(colors: [Color(red: 1, green: 0.66, blue: 0.42), Theme.ember.accent, Theme.ember.accent2],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: 400, height: 400)
            RoundedRectangle(cornerRadius: 230, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 4)
                .frame(width: 824, height: 824)
        }
        .frame(width: 1024, height: 1024)
    }
}
