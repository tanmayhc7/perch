import AppKit
import LedgerKit
import SwiftUI

struct ExpandedView: View {
    @Environment(NotchState.self) private var state
    @Environment(ShelfModel.self) private var shelf
    @Environment(PromptModel.self) private var prompt
    @Environment(\.snapshotMode) private var snapshot
    // `State` written out: the command-line SDK has no @State macro plugin.
    private let _appeared = State(initialValue: false)
    private let _dropTargeted = State(initialValue: false)

    var body: some View {
        let g = state.geometry
        let shown = _appeared.wrappedValue || snapshot
        VStack(spacing: 0) {
            HeaderRow().frame(height: g.height)
                .modifier(Entrance(index: 0, shown: shown))
            Spacer().frame(height: 6)
            Group {
                if state.dropMode {
                    DropTargets()
                        .transition(.scale(scale: 0.96).combined(with: .opacity))
                } else if prompt.phase != .idle {
                    AnswerPanel()
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                } else {
                    SlideDeck()
                        .transition(.opacity)
                }
            }
            .frame(height: NotchLayout.tileHeight)
            .modifier(Entrance(index: 1, shown: shown))
            if !shelf.items.isEmpty {
                ShelfStrip()
                    .frame(height: NotchLayout.shelfHeight)
                    .padding(.top, NotchLayout.gap)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .modifier(Entrance(index: 2, shown: shown))
            }
            PromptBar()
                .frame(height: NotchLayout.promptHeight)
                .padding(.top, NotchLayout.gap)
                .modifier(Entrance(index: 3, shown: shown))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, NotchLayout.inset + NotchLayout.shoulder(expanded: true))
        .onAppear { _appeared.wrappedValue = true }
        // Files dropped anywhere on the open notch switch it to the drop targets.
        .modifier(DropCatcher(on: !snapshot, targeted: _dropTargeted.projectedValue))
        .onChange(of: _dropTargeted.wrappedValue) { _, t in if t { state.dropMode = true } }
        .animation(.notch, value: state.dropMode)
        .animation(.notch, value: prompt.phase == .idle)
        .animation(.notch, value: shelf.items.count)
    }
}

// MARK: - Header

struct HeaderRow: View {
    @Environment(NotchState.self) private var state
    @Environment(ClaudeModel.self) private var claude
    @Environment(ShelfModel.self) private var shelf
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 7) {
                Spark(theme: settings.theme, spinning: claude.stats.isResponding).frame(width: 12, height: 12)
                if claude.stats.isResponding {
                    Text("\(claude.stats.responding.count) responding")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.9))
                } else {
                    Text("perch").font(.system(size: 11, weight: .semibold, design: .rounded)).foregroundStyle(.white.opacity(0.6))
                }
                SlideDots().padding(.leading, 4)
                Spacer(minLength: 0)
            }
            .padding(.leading, 4)
            Spacer(minLength: state.geometry.width + 16)
            HStack(spacing: 4) {
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: "tray.and.arrow.down").font(.system(size: 10, weight: .semibold))
                    Text("Drop files · AirDrop or shelf").font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.white.opacity(0.55))
                .padding(.horizontal, 9)
                .frame(height: 22)
                .overlay(Capsule().strokeBorder(.white.opacity(0.16), style: StrokeStyle(lineWidth: 0.75, dash: [3, 2.5])))
                .help("Drag files onto the notch to AirDrop them or hold them on the shelf")
                SettingsMenu()
            }
        }
    }
}

struct SettingsMenu: View {
    @Environment(AppSettings.self) private var settings
    @Environment(FocusLink.self) private var focus
    @Environment(FocusMusic.self) private var music
    @Environment(CalendarModel.self) private var calendar
    @Environment(NotchState.self) private var state
    @Environment(Updater.self) private var updater
    @Environment(WidgetHub.self) private var widgets
    @Environment(ClaudeModel.self) private var claude
    @Environment(CodexModel.self) private var codex
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        @Bindable var s = settings
        Menu {
            Picker("Theme", selection: $s.theme) {
                ForEach(Theme.allCases) { Text($0.name).tag($0) }
            }
            Picker("Usage meter", selection: Binding(get: { settings.usageSource }, set: { v in
                settings.usageSource = v
                codex.refresh()
            })) {
                ForEach(UsageSource.allCases) { Text($0.name).tag($0) }
            }
            Toggle("Open on hover", isOn: $s.hoverToExpand)
            Toggle("Alert when a session finishes", isOn: $s.finishAlerts)
            Toggle("Do Not Disturb during focus timer", isOn: Binding(get: { settings.focusDND }, set: { on in
                settings.focusDND = on
                if on { focus.enable() }
            }))
            Menu(music.title.map { "Focus music: \($0)" } ?? "Focus music") {
                Button("Choose a file…") { music.chooseFile() }
                Button("Use a YouTube link…") { music.chooseYouTube() }
                if music.source != nil { Divider(); Button("No focus music") { music.remove() } }
            }
            Menu(calendar.hiddenCount > 0 ? "Calendars (\(calendar.hiddenCount) off)" : "Calendars") {
                if !calendar.hasAccess {
                    Text(calendar.access == .notDetermined ? "Click Show my calendar first" : "Allow Calendars in System Settings")
                } else {
                    ForEach(calendar.groups) { group in
                        Section(group.title) {
                            ForEach(group.calendars) { cal in
                                Toggle(cal.title, isOn: Binding(get: { calendar.isShown(cal.id) }, set: { calendar.setShown(cal.id, $0) }))
                            }
                        }
                    }
                    Divider()
                    Button(calendar.syncing ? "Reloading…" : "Reload calendars") { calendar.sync(force: true) }.disabled(calendar.syncing)
                    if calendar.hiddenCount > 0 { Button("Show all calendars") { calendar.showAll() } }
                }
                Button("Add a Google or other account…") { CalendarModel.openAccountSettings() }
            }
            Menu("Nest") {
                Section("Show in your Nest") {
                    ForEach(Widget.allCases) { w in
                        Toggle(w.name, isOn: Binding(get: { settings.isOn(w) }, set: { on in
                            settings.set(w, on: on)
                            // Slides come and go with the widgets: stay on one that still exists.
                            if !settings.slides.contains(state.slide) { state.slide = .home }
                            widgets.opened()
                        }))
                    }
                }
                Divider()
                if settings.isOn(.links) { Button("Edit quick links…") { settings.editQuickLinks() } }
                if settings.isOn(.weather) { Button("Change weather city…") { widgets.weather.chooseCity() } }
                if settings.isOn(.clipboard) { Button("Clear clipboard history") { widgets.clipboard.clear() } }
                Text("Three to a slide; more make another slide")
                Text("Swipe sideways with two fingers to get there")
            }
            Toggle("Open at login", isOn: $s.launchAtLogin)
            Divider()
            Button(updater.menuTitle) { updater.run() }.disabled(updater.busy)
            Toggle("Tell me when an update is out", isOn: $s.updateNotices)
            if let v = updater.current { Text("Version \(v)") }
            Button("Perch on GitHub") { NSWorkspace.shared.open(URL(string: "https://github.com/tanmayhc7/perch")!) }
            Button("Quit Perch") { NSApp.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white.opacity(0.7))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        // A dot while an update is waiting, so it's noticed without opening the menu.
        .overlay(alignment: .topTrailing) {
            if updater.available != nil {
                Circle().fill(settings.theme.accent).frame(width: 7, height: 7).offset(x: -2, y: 1).allowsHitTesting(false)
            }
        }
        .snapshotStandIn(snapshot) {
            Image(systemName: "ellipsis").font(.system(size: 12, weight: .bold)).foregroundStyle(.white.opacity(0.7)).frame(width: 26, height: 22)
        }
    }
}

// MARK: - Tiles

struct TilesRow: View {
    @Environment(AppSettings.self) private var settings

    var body: some View {
        HStack(spacing: NotchLayout.gap) {
            Group { if settings.usageSource == .codex { CodexTile() } else { ClaudeTile() } }.frame(width: 300)
            MusicTile()
            VStack(spacing: NotchLayout.gap) {
                CaptureTile()
                TimerTile()
            }
            .frame(width: 162)
        }
    }
}

struct ClaudeTile: View {
    @Environment(ClaudeModel.self) private var claude
    @Environment(AppSettings.self) private var settings
    // `State` written out: the command-line SDK has no @State macro plugin.
    @Environment(NotchState.self) private var state
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        let s = claude.stats
        let theme = settings.theme
        Tile {
            if !claude.loaded {
                LoadingPlaceholder(caption: "Loading Claude stats…", theme: theme, ring: true)
            } else if !claude.ledgerFound {
                VStack(alignment: .leading, spacing: 6) {
                    Text("CLAUDE CODE").label()
                    Text("No token-meter ledger yet").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
                    Text("Install the token-meter plugin in Claude Code to see live usage here.")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
                    Button("Get token-meter") { NSWorkspace.shared.open(URL(string: "https://github.com/tanmayhc7/claude-token-meter")!) }
                        .buttonStyle(PillButtonStyle(theme: theme, prominent: true))
                }
            } else if snapshot {
                // Pictures can't scroll: they show whichever page is selected.
                if state.claudePage == "budget" { BudgetPage() } else { statsPage(s, theme: theme) }
            } else {
                // Two pages: the stats, and (a swipe left) the budget settings.
                ZStack(alignment: .bottomTrailing) {
                    // Tells the slide swipe where this tile is, so a swipe here turns its pages instead.
                    GeometryReader { geo in
                        let frame = geo.frame(in: .global)
                        Color.clear.onAppear { state.claudeFrame = frame }.onChange(of: frame) { _, f in state.claudeFrame = f }
                    }
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            statsPage(s, theme: theme).containerRelativeFrame([.horizontal, .vertical]).id("stats")
                            BudgetPage().containerRelativeFrame([.horizontal, .vertical]).id("budget")
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.never)
                    .scrollPosition(id: Binding<String?>(get: { state.claudePage }, set: { if let v = $0 { state.claudePage = v } }))
                    PageDots(pages: [("stats", "Usage"), ("budget", "Budget")], selected: state.claudePage) { id in
                        withAnimation(.notch) { state.claudePage = id }
                    }
                    .offset(x: 2, y: 4)
                }
            }
        }
    }

    @ViewBuilder private func statsPage(_ s: ClaudeStats, theme: Theme) -> some View {
                VStack(alignment: .leading, spacing: 9) {
                    HStack(alignment: .center, spacing: 14) {
                        gauge(s, theme: theme).frame(width: 78, height: 78)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(alignment: .firstTextBaseline, spacing: 5) {
                                Text(TokenFormat.short(s.windowTokens))
                                    .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(.white)
                                    .contentTransition(.numericText())
                                    .fixedSize().layoutPriority(1)
                                Text("last \(s.windowText)").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                                Spacer(minLength: 0)
                                if let model = s.model {
                                    // Gives way before the token count does: the count keeps its width.
                                    Text(Transcript.displayName(model))
                                        .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
                                        .lineLimit(1).minimumScaleFactor(0.75)
                                        .padding(.horizontal, 6).frame(height: 17)
                                        .background(Capsule().fill(.white.opacity(0.09)))
                                        .help("\(model): the model in use now (the responding session, or the latest one)")
                                }
                            }
                            HStack(spacing: 10) {
                                stat("TODAY", TokenFormat.short(s.todayTokens))
                                stat("COST", s.windowUSD < 1000 ? String(format: "$%.2f", s.windowUSD) : "$" + TokenFormat.short(s.windowUSD))
                                stat("BURN", "\(TokenFormat.short(s.burnPerMinute))/m", warn: s.burnPerMinute >= 40_000)
                            }
                            Sparkline(values: s.burnHistory, theme: theme).frame(height: 16)
                        }
                    }
                    Spacer(minLength: 0)
                    sessions(s, theme: theme)
                }
    }

    /// The ring is the burn rate, against token-meter's warning line (40k counted tokens a minute); the budget has its own page.
    @ViewBuilder private func gauge(_ s: ClaudeStats, theme: Theme) -> some View {
        ZStack {
            ProgressRing(progress: s.burnPerMinute / 40_000, theme: theme, lineWidth: 7, warn: s.burnPerMinute >= 40_000)
            VStack(spacing: -1) {
                Text(TokenFormat.short(s.burnPerMinute))
                    .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
                Text("tok/min").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .help("Burn rate: counted tokens per minute over the last few minutes. The ring fills toward token-meter's warning line (40k/min)."
              + (s.budgetRemainingText.map { "\nBudget: \($0). Swipe the tile left for the budget." } ?? "\nSwipe the tile left to set a budget."))
    }

    private func stat(_ label: String, _ value: String, warn: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).label()
            Text(value).font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(warn ? Color(red: 1, green: 0.74, blue: 0.25) : .white.opacity(0.88))
        }
    }

    @ViewBuilder private func sessions(_ s: ClaudeStats, theme: Theme) -> some View {
        HStack(spacing: 6) {
            if s.sessions.isEmpty {
                Text("No Claude Code sessions in the last \(s.windowText)")
                    .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.45))
            }
            ForEach(s.sessions.prefix(2)) { a in
                HStack(spacing: 5) {
                    Circle()
                        .fill(a.state == .responding ? AnyShapeStyle(theme.gradient)
                              : AnyShapeStyle(a.state == .active ? Color.white.opacity(0.6) : Color.white.opacity(0.22)))
                        .frame(width: 6, height: 6)
                        .phaseAnimator(a.state == .responding ? [1.0, 0.35] : [1.0]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
                    Text(a.project).lineLimit(1).truncationMode(.tail).frame(maxWidth: 92, alignment: .leading).fixedSize()
                        .font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.82))
                    Text(TokenFormat.short(a.windowTokens)).font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.4))
                }
                .padding(.horizontal, 7)
                .frame(height: 20)
                .background(Capsule().fill(.white.opacity(0.06)))
                .help("\(a.project): \(a.state == .responding ? "responding" : a.state == .active ? "active" : "idle")")
            }
            if s.sessions.count > 2 {
                Text("+\(s.sessions.count - 2)").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.45))
            }
            Spacer(minLength: 0)
        }
    }
}

/// Spotify and Apple Music share one tile: swipe sideways (or click the dots) to switch.
/// It turns to whichever app starts playing.
struct MusicTile: View {
    @Environment(MediaHub.self) private var media
    @Environment(FocusMusic.self) private var music
    @Environment(NotchState.self) private var state
    @Environment(\.snapshotMode) private var snapshot

    /// A page in the tile: a music app, or the focus music once one is chosen.
    private enum Page: Identifiable {
        case player(PlayerModel)
        case focus
        var id: String { if case .player(let p) = self { p.id } else { FocusMusic.pageID } }
        var name: String { if case .player(let p) = self { p.source.name } else { "Focus music" } }
    }

    var body: some View {
        let pages: [Page] = media.visible.map { .player($0) } + (music.source != nil ? [.focus] : [])
        let selected = pages.first { $0.id == media.selectedID } ?? pages[0]
        Tile(padding: 0) {
            ZStack(alignment: .topTrailing) {
                // Tells the slide swipe where this tile is, while it has pages of its own to swipe through.
                GeometryReader { geo in
                    let frame = pages.count > 1 ? geo.frame(in: .global) : .zero
                    Color.clear.onAppear { state.musicFrame = frame }.onChange(of: frame) { _, f in state.musicFrame = f }
                }
                if snapshot || pages.count < 2 {
                    page(selected, paged: pages.count > 1)
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 0) {
                            ForEach(pages) { p in
                                page(p, paged: true)
                                    .containerRelativeFrame(.horizontal)
                                    .id(p.id)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollTargetBehavior(.paging)
                    .scrollIndicators(.never)
                    .scrollPosition(id: Binding<String?>(get: { selected.id }, set: { if let v = $0 { media.selectedID = v } }))
                }
                if pages.count > 1 {
                    PageDots(pages: pages.map { ($0.id, $0.name) }, selected: selected.id) { id in
                        withAnimation(.notch) { media.selectedID = id }
                    }
                    .padding(.top, 9).padding(.trailing, 10)
                }
            }
        }
    }

    @ViewBuilder private func page(_ p: Page, paged: Bool) -> some View {
        switch p {
        case .player(let player): PlayerPage(player: player, paged: paged)
        case .focus: FocusMusicPage(paged: paged)
        }
    }
}

/// Which page the tile shows. Click a dot to jump to it.
private struct PageDots: View {
    var pages: [(id: String, name: String)]
    var selected: String
    var pick: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(pages, id: \.id) { p in
                Capsule()
                    .fill(.white.opacity(p.id == selected ? 0.85 : 0.25))
                    .frame(width: p.id == selected ? 12 : 5, height: 5)
                    .contentShape(Rectangle().inset(by: -4))
                    .onTapGesture { pick(p.id) }
                    .help(p.name)
            }
        }
        .animation(.notch, value: selected)
        .help("Swipe sideways to switch between \(pages.map(\.name).formatted(.list(type: .or)))")
    }
}

/// The focus music's page in the tile: what plays, and play/pause and stop while a focus timer runs.
struct FocusMusicPage: View {
    var paged = false
    @Environment(FocusMusic.self) private var music
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let theme = settings.theme
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                artwork.frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(music.title ?? "Focus music").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(music.isYouTube ? (music.youTubeEngine == "Brave" ? "YouTube · via Brave" : "YouTube") : "Focus music")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                }
                .padding(.trailing, paged ? 16 : 0)
                Spacer(minLength: 0)
            }
            Text(status).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                Spacer(minLength: 0)
                if music.inSession {
                    IconButton(symbol: music.playing ? "pause.fill" : "play.fill", size: 32, filled: true, theme: theme,
                               help: music.playing ? "Pause the music (the timer keeps going)" : "Play the music") { music.toggleMute() }
                        .disabled(!music.timerRunning)
                        .opacity(music.timerRunning ? 1 : 0.4)
                    IconButton(symbol: "stop.fill", size: 26, help: "Stop the music for this focus session") { music.stopForSession() }
                        .disabled(music.muted && !music.playing)
                        .opacity(music.muted && !music.playing ? 0.4 : 1)
                } else {
                    Menu {
                        Button("Choose a file…") { music.chooseFile() }
                        Button("Use a YouTube link…") { music.chooseYouTube() }
                        Divider()
                        Button("No focus music") { music.remove() }
                    } label: {
                        Text("Change").font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 10).padding(.vertical, 4)
                            .background(Capsule().fill(.white.opacity(0.1)))
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
                Spacer(minLength: 0)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            Color.clear.overlay {
                if let art = music.artwork {
                    Image(nsImage: art).resizable().scaledToFill().blur(radius: 30).opacity(music.playing ? 0.38 : 0.2).saturation(1.4)
                }
            }
            .clipped()
        )
    }

    private var status: String {
        if !music.inSession { return "Plays during 25 and 50 min focus timers" }
        if music.playing { return music.isYouTube ? "Playing until the timer ends" : "Looping until the timer ends" }
        if !music.timerRunning { return "Paused with the timer" }
        return "Stopped for this session"
    }

    @ViewBuilder private var artwork: some View {
        if let art = music.artwork {
            Image(nsImage: art).resizable().scaledToFill()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08))
                .overlay(Image(systemName: music.isYouTube ? "play.rectangle.fill" : "music.note").foregroundStyle(.white.opacity(0.4)))
        }
    }
}

/// One music app's page in the tile.
struct PlayerPage: View {
    let player: PlayerModel
    /// More than one page: leave room for the dots.
    var paged = false
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let theme = settings.theme
        Group {
            if player.running && !player.loaded {
                LoadingPlaceholder(caption: "Loading \(player.source.name)…", theme: theme)
            } else if player.hasTrack {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        artwork.frame(width: 54, height: 54)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(player.title).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(player.artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                        }
                        .padding(.trailing, paged ? 16 : 0)
                        Spacer(minLength: 0)
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        let pos = player.position(at: ctx.date)
                        VStack(spacing: 3) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.12))
                                    Capsule().fill(theme.gradient)
                                        .frame(width: geo.size.width * (player.duration > 0 ? pos / player.duration : 0))
                                }
                            }
                            .frame(height: 3)
                            HStack {
                                Text(FocusTimer.format(pos))
                                Spacer()
                                Text(player.duration > 0 ? FocusTimer.format(player.duration) : "Live")
                            }
                            .font(.system(size: 9, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.4))
                        }
                    }
                    HStack(spacing: 14) {
                        Spacer(minLength: 0)
                        IconButton(symbol: "backward.fill", size: 26, help: "Previous") { player.previous() }
                        IconButton(symbol: player.playing ? "pause.fill" : "play.fill", size: 32, filled: true, theme: theme,
                                   help: player.playing ? "Pause" : "Play") { player.playPause() }
                        IconButton(symbol: "forward.fill", size: 26, help: "Next") { player.next() }
                        Spacer(minLength: 0)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(player.source.name.uppercased()).label()
                    Spacer(minLength: 0)
                    Image(systemName: "waveform").font(.system(size: 22, weight: .light)).foregroundStyle(theme.gradient)
                    Text(statusText).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white.opacity(0.85))
                        .fixedSize(horizontal: false, vertical: true)
                    if player.installed, !player.running {
                        Button("Open \(player.source.name)") { player.openApp() }.buttonStyle(PillButtonStyle(theme: theme))
                    } else if player.permissionDenied {
                        Button("Open Settings") {
                            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                        }.buttonStyle(PillButtonStyle(theme: theme))
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            // The artwork, blurred, glows through the page.
            Color.clear.overlay {
                if let art = player.artwork, player.hasTrack, player.loaded {
                    Image(nsImage: art).resizable().scaledToFill().blur(radius: 30).opacity(0.38).saturation(1.4)
                }
            }
            .clipped()
        )
    }

    private var statusText: String {
        let name = player.source.name
        if !player.installed { return "\(name) isn't installed" }
        if !player.running { return "\(name) is closed" }
        if player.permissionDenied { return "Allow Perch to control \(name)" }
        return "Nothing playing"
    }

    @ViewBuilder private var artwork: some View {
        if let art = player.artwork {
            Image(nsImage: art).resizable().scaledToFill()
                .frame(width: 54, height: 54)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .shadow(color: .black.opacity(0.5), radius: 6, y: 3)
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.08))
                .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.4)))
        }
    }
}

/// Screenshot and Record, side by side: the Home slide's top-right tile. Both run macOS's own `screencapture` (see `ScreenCapture`).
struct CaptureTile: View {
    @Environment(ScreenCapture.self) private var capture

    var body: some View {
        Tile(padding: 8) {
            HStack(spacing: 6) {
                CaptureButton(symbol: "camera.viewfinder", title: "Screenshot", tint: nil,
                              help: "Drag over an area to capture it. Space switches to a window, Esc cancels, hold Control to copy instead of save.") {
                    capture.screenshot()
                }
                .opacity(capture.isRecording ? 0.4 : 1)
                .disabled(capture.isRecording || capture.selecting || capture.starting)
                if let since = capture.recordingSince {
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        CaptureButton(symbol: "stop.fill", title: elapsed(ctx.date.timeIntervalSince(since)), tint: Color(red: 1, green: 0.36, blue: 0.36),
                                      help: "Stop recording") { capture.stopRecording() }
                    }
                } else {
                    CaptureButton(symbol: "record.circle", title: "Record", tint: nil,
                                  help: "Record the main screen until you press Stop. The recording is saved where screenshots go.") {
                        capture.toggleRecording()
                    }
                    .disabled(capture.selecting || capture.starting)
                }
            }
        }
    }

    private func elapsed(_ t: TimeInterval) -> String {
        let s = max(0, Int(t))
        return String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// An icon over a label, as a button that lifts on hover.
private struct CaptureButton: View {
    var symbol: String
    var title: String
    var tint: Color?
    var help: String
    var action: () -> Void
    private let _hover = State(initialValue: false)

    var body: some View {
        let hover = _hover.wrappedValue
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                    .foregroundStyle(tint ?? .white.opacity(hover ? 1 : 0.85))
                Text(title).font(.system(size: 10, weight: .semibold).monospacedDigit()).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tint.map { $0.opacity(0.2) } ?? .white.opacity(hover ? 0.14 : 0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScale())
        .onHover { h in _hover.wrappedValue = h }
        .help(help)
    }
}

struct TimerTile: View {
    @Environment(FocusTimer.self) private var timer
    @Environment(FocusLink.self) private var focus
    @Environment(FocusMusic.self) private var music
    @Environment(AppSettings.self) private var settings

    var body: some View {
        let theme = settings.theme
        Tile(padding: 10) {
            if timer.phase == .idle {
                VStack(alignment: .leading, spacing: 6) {
                    Text("FOCUS").label()
                    HStack(spacing: 5) {
                        ForEach([(25.0, "Focus"), (50.0, "Deep work"), (5.0, "Break")], id: \.0) { m, label in
                            Button("\(Int(m))m") { timer.start(minutes: m, label: label) }
                                .buttonStyle(PillButtonStyle(theme: theme))
                                .help("\(label): \(Int(m)) minutes")
                        }
                    }
                }
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    HStack(spacing: 6) {
                        ProgressRing(progress: timer.progress(at: ctx.date), theme: theme, lineWidth: 3.5).frame(width: 28, height: 28)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(FocusTimer.format(timer.remaining(at: ctx.date)))
                                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
                                .lineLimit(1).fixedSize()
                            HStack(spacing: 3) {
                                if focus.active {
                                    Image(systemName: "moon.fill").font(.system(size: 8)).foregroundStyle(theme.gradient)
                                        .help("Do Not Disturb is on until the timer ends")
                                }
                                if music.playing {
                                    Image(systemName: "music.note").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(theme.gradient)
                                        .help("\(music.title ?? "Focus music") is playing; pause or stop it in the music tile")
                                }
                                Text(timer.phase == .paused ? "Paused" : timer.label).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                                    .lineLimit(1)
                            }
                        }
                        .layoutPriority(1)
                        Spacer(minLength: 0)
                        IconButton(symbol: timer.phase == .paused ? "play.fill" : "pause.fill", size: 22) { timer.toggle() }
                        IconButton(symbol: "xmark", size: 22) { timer.stop() }
                    }
                }
            }
        }
    }
}

// MARK: - Prompt

struct PromptBar: View {
    @Environment(PromptModel.self) private var prompt
    @Environment(AppSettings.self) private var settings
    @Environment(NotchState.self) private var state
    @FocusState private var focused: Bool
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        @Bindable var p = prompt
        let theme = settings.theme
        HStack(spacing: 10) {
            Spark(theme: theme, spinning: prompt.phase == .running).frame(width: 14, height: 14)
            if snapshot {
                Text(prompt.text.isEmpty ? "Ask Claude anything…" : prompt.text).font(.system(size: 13))
                    .foregroundStyle(.white.opacity(prompt.text.isEmpty ? 0.35 : 0.95))
                Spacer()
            } else {
                TextField("Ask Claude anything…", text: $p.text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($focused)
                    .onSubmit { prompt.send(model: settings.promptModel) }
                    .onExitCommand { focused = false; state.collapseAction() }
                    .onTapGesture { state.focusPromptAction(); focused = true }
            }
            Menu {
                ForEach(PromptModel.models, id: \.id) { m in
                    Button { settings.promptModel = m.id } label: {
                        if settings.promptModel == m.id { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
            } label: {
                Text(PromptModel.models.first { $0.id == settings.promptModel }?.name ?? "Haiku")
                    .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
                    .padding(.horizontal, 8).frame(height: 22)
                    .background(Capsule().fill(.white.opacity(0.08)))
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Model for questions from the notch")
            .snapshotStandIn(snapshot) { modelChip }
            if prompt.phase == .running {
                IconButton(symbol: "stop.fill", size: 26, help: "Stop") { prompt.cancel() }
            } else {
                IconButton(symbol: "arrow.up", size: 26, weight: .bold, filled: !prompt.text.isEmpty, theme: theme, help: "Ask (Return)") {
                    prompt.send(model: settings.promptModel)
                }
            }
        }
        .padding(.leading, 14).padding(.trailing, 7)
        // Glass, once the notch is in use: solid like the tiles.
        .background(Capsule().fill(settings.theme == .glass && state.engaged ? AnyShapeStyle(Color(white: 0.09)) : AnyShapeStyle(.white.opacity(focused ? 0.1 : 0.06))))
        .overlay(Capsule().strokeBorder(focused ? AnyShapeStyle(theme.gradient.opacity(0.7)) : AnyShapeStyle(.white.opacity(0.1)), lineWidth: focused ? 1 : 0.75))
        .animation(.easeOut(duration: 0.2), value: focused)
        .onChange(of: focused) { _, f in
            state.pinned = f
            if f { state.focusPromptAction() }
        }
    }
}

extension PromptBar {
    var modelChip: some View {
        Text(PromptModel.models.first { $0.id == settings.promptModel }?.name ?? "Haiku")
            .font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(.white.opacity(0.08)))
    }
}

struct AnswerPanel: View {
    @Environment(PromptModel.self) private var prompt
    @Environment(AppSettings.self) private var settings

    /// Inline markdown (bold, code, links), keeping line breaks. Plain text if it doesn't parse.
    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace,
                                                          failurePolicy: .returnPartiallyParsedIfPossible)))
            ?? AttributedString(s)
    }

    var body: some View {
        let theme = settings.theme
        Tile(padding: 12) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "person.fill").font(.system(size: 9)).foregroundStyle(.white.opacity(0.4))
                    Text(prompt.asked).font(.system(size: 11, weight: .medium)).foregroundStyle(.white.opacity(0.55)).lineLimit(1)
                    Spacer(minLength: 0)
                    if let c = prompt.costUSD {
                        Text(String(format: "$%.4f", c)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.white.opacity(0.35))
                    }
                    if !prompt.answer.isEmpty {
                        IconButton(symbol: "doc.on.doc", size: 22, help: "Copy answer") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(prompt.answer, forType: .string)
                        }
                    }
                    IconButton(symbol: "xmark", size: 22, help: "Close") { prompt.reset() }
                }
                SnapScroll {
                    Group {
                        switch prompt.phase {
                        case .failed(let msg):
                            Text(msg).foregroundStyle(Color(red: 1, green: 0.5, blue: 0.5))
                        case .running where prompt.answer.isEmpty:
                            Text("Thinking…").foregroundStyle(theme.gradient)
                                .phaseAnimator([0.4, 1.0]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.7) }
                        default:
                            Text(Self.markdown(prompt.answer)).foregroundStyle(.white.opacity(0.92)).textSelection(.enabled)
                        }
                    }
                    .font(.system(size: 12.5))
                    .lineSpacing(2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - Drop zone and shelf

struct DropTargets: View {
    @Environment(ShelfModel.self) private var shelf
    @Environment(NotchState.self) private var state
    @Environment(AppSettings.self) private var settings
    // `State` written out: the command-line SDK has no @State macro plugin.
    private let _overAirDrop = State(initialValue: false)
    private var overAirDrop: Bool { get { _overAirDrop.wrappedValue } nonmutating set { _overAirDrop.wrappedValue = newValue } }
    // `State` written out: the command-line SDK has no @State macro plugin.
    private let _overShelf = State(initialValue: false)
    private var overShelf: Bool { get { _overShelf.wrappedValue } nonmutating set { _overShelf.wrappedValue = newValue } }

    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        HStack(spacing: NotchLayout.gap) {
            if snapshot {
                target(symbol: "dot.radiowaves.left.and.right", title: "AirDrop", subtitle: "Send to a nearby device", hot: false)
                target(symbol: "tray.and.arrow.down.fill", title: "Shelf", subtitle: "Hold here, drag out later", hot: true)
            } else {
                target(symbol: "dot.radiowaves.left.and.right", title: "AirDrop", subtitle: "Send to a nearby device", hot: overAirDrop)
                    .onDrop(of: [.fileURL], isTargeted: _overAirDrop.projectedValue) { providers in
                        ShelfModel.loadURLs(providers) { urls in
                            state.dropMode = false
                            ShelfModel.airDrop(urls)
                        }
                        return true
                    }
                target(symbol: "tray.and.arrow.down.fill", title: "Shelf", subtitle: "Hold here, drag out later", hot: overShelf)
                    .onDrop(of: [.fileURL], isTargeted: _overShelf.projectedValue) { providers in
                        ShelfModel.loadURLs(providers) { urls in
                            shelf.add(urls)
                            state.dropMode = false
                        }
                        return true
                    }
            }
        }
    }

    private func target(symbol: String, title: String, subtitle: String, hot: Bool) -> some View {
        let theme = settings.theme
        return VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .symbolRenderingMode(.monochrome)
                .foregroundStyle(hot ? AnyShapeStyle(theme.gradient) : AnyShapeStyle(.white.opacity(0.75)))
                .symbolEffect(.bounce, value: hot)
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            Text(subtitle).font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(hot ? AnyShapeStyle(theme.gradient.opacity(0.16)) : AnyShapeStyle(.white.opacity(0.04)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(hot ? AnyShapeStyle(theme.gradient) : AnyShapeStyle(.white.opacity(0.18)),
                              style: StrokeStyle(lineWidth: hot ? 1.5 : 1, dash: hot ? [] : [5, 4]))
        )
        .scaleEffect(hot ? 1.02 : 1)
        .animation(.notch, value: hot)
    }
}

struct ShelfStrip: View {
    @Environment(ShelfModel.self) private var shelf
    @Environment(AppSettings.self) private var settings

    var body: some View {
        Tile(padding: 8) {
            HStack(spacing: 8) {
                SnapScroll(axis: .horizontal) {
                    HStack(spacing: 6) {
                        ForEach(shelf.items) { item in
                            ShelfItemView(item: item)
                        }
                    }
                }
                VStack(spacing: 4) {
                    Button("AirDrop all") { shelf.airDropAll() }.buttonStyle(PillButtonStyle(theme: settings.theme))
                    Button("Clear") { shelf.clear() }.buttonStyle(PillButtonStyle(theme: settings.theme))
                }
                .fixedSize()
            }
        }
    }
}

struct ShelfItemView: View {
    let item: ShelfModel.Item
    @Environment(ShelfModel.self) private var shelf
    // `State` written out: the command-line SDK has no @State macro plugin.
    private let _hover = State(initialValue: false)
    private var hover: Bool { get { _hover.wrappedValue } nonmutating set { _hover.wrappedValue = newValue } }

    var body: some View {
        VStack(spacing: 2) {
            Image(nsImage: item.icon).resizable().frame(width: 28, height: 28)
            Text(item.name).font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.8))
                .lineLimit(1).truncationMode(.middle).frame(width: 66)
        }
        .padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(hover ? 0.1 : 0)))
        .overlay(alignment: .topTrailing) {
            if hover {
                Button { shelf.remove(item) } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
                .offset(x: 2, y: -2)
            }
        }
        .onHover { hover = $0 }
        .modifier(ShelfItemActions(item: item))
    }
}

/// Drag out and the context menu (left out of snapshots, which can't draw them).
private struct ShelfItemActions: ViewModifier {
    let item: ShelfModel.Item
    @Environment(ShelfModel.self) private var shelf
    @Environment(\.snapshotMode) private var snapshot

    func body(content: Content) -> some View {
        if snapshot {
            content
        } else {
            content
                .onDrag { ShelfModel.dragProvider(for: item.url) }
                .help(item.url.path)
                .contextMenu {
                    Button("Open") { NSWorkspace.shared.open(item.url) }
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                    Button("AirDrop") { ShelfModel.airDrop([item.url]) }
                    Divider()
                    Button("Remove from shelf") { shelf.remove(item) }
                }
        }
    }
}

/// Each section of the open notch drops into place a beat after the one above it.
struct Entrance: ViewModifier {
    var index: Int
    var shown: Bool

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : -12)
            .scaleEffect(shown ? 1 : 0.96, anchor: .top)
            .blur(radius: shown ? 0 : 3)
            .animation(.spring(response: 0.34, dampingFraction: 0.8).delay(Double(index) * 0.035), value: shown)
    }
}

/// `.onDrop` on the whole open notch (left out of snapshots, which can't draw it).
private struct DropCatcher: ViewModifier {
    var on: Bool
    var targeted: Binding<Bool>

    func body(content: Content) -> some View {
        if on {
            content.onDrop(of: [.fileURL], isTargeted: targeted) { _ in false }
        } else {
            content
        }
    }
}

// MARK: - Loading

/// Placeholder bars that breathe, with a caption, while a tile's data loads.
struct LoadingPlaceholder: View {
    var caption: String
    var theme: Theme
    var ring = false

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if ring {
                ZStack {
                    Circle().stroke(.white.opacity(0.08), lineWidth: 7)
                    Circle().trim(from: 0, to: 0.28)
                        .stroke(theme.gradient, style: StrokeStyle(lineWidth: 7, lineCap: .round))
                        .phaseAnimator([0.0, 360.0]) { v, a in v.rotationEffect(.degrees(a)) } animation: { _ in .linear(duration: 0.9) }
                }
                .frame(width: 78, height: 78)
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(0.09)).frame(width: 54, height: 54)
            }
            VStack(alignment: .leading, spacing: 7) {
                bar(0.1, max: 90, height: 14)
                bar(0.07, max: 130, height: 9)
                bar(0.07, max: 70, height: 9)
                Text(caption).font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.5)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .phaseAnimator([1.0, 0.45]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.75) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func bar(_ white: Double, max: CGFloat, height: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(.white.opacity(white)).frame(maxWidth: max).frame(height: height)
    }
}
