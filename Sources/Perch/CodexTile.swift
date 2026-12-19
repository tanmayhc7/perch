import AppKit
import LedgerKit
import SwiftUI

/// Which assistant's usage the first tile shows. Picked in the ⋯ menu; Claude Code unless changed.
enum UsageSource: String, CaseIterable, Identifiable {
    case claude, codex
    var id: String { rawValue }
    var name: String { self == .claude ? "Claude Code" : "Codex" }
}

/// Codex usage from Codex's own session logs (`CodexReader`): its 5-hour and weekly limits, and tokens used.
/// Reads only while Codex is the chosen source, and warns once when a limit is nearly used up.
@MainActor @Observable
final class CodexModel {
    var usage = CodexUsage()
    /// The logs have been read at least once.
    var loaded = false

    @ObservationIgnored var onAlert: ((Toast) -> Void)?
    /// Codex is the chosen source (set from the settings).
    @ObservationIgnored var isActive: () -> Bool = { false }
    @ObservationIgnored private let reader = CodexReader()
    @ObservationIgnored private let queue = DispatchQueue(label: "perch.codex", qos: .utility)
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var reading = false
    /// The reset time last warned about, per window length. Codex recomputes a window's reset time on every report and
    /// it wobbles by a second or so, so only a clearly later reset (a new window) can warn again.
    @ObservationIgnored private var warnedReset: [Int: Date] = [:]

    func start() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func refresh() {
        guard isActive(), !reading else { return }
        reading = true
        let reader = self.reader
        queue.async {
            let u = reader.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.reading = false
                    if u != self.usage { self.usage = u }
                    self.loaded = true
                    self.checkLimits(u)
                }
            }
        }
    }

    private func checkLimits(_ u: CodexUsage) {
        let now = Date()
        for limit in [u.primary, u.secondary].compactMap({ $0 }) where limit.used(now: now) >= 90 {
            if let last = warnedReset[limit.windowMinutes], limit.resetsAt < last.addingTimeInterval(10 * 60) { continue }
            warnedReset[limit.windowMinutes] = limit.resetsAt
            onAlert?(Toast(symbol: "gauge.with.dots.needle.100percent", tint: .warning,
                           title: "Codex \(limit.name.lowercased()) limit \(Int(limit.used(now: now).rounded()))% used",
                           subtitle: "Resets \(CodexTile.resetText(limit.resetsAt, now: now))"))
        }
    }
}

struct CodexTile: View {
    @Environment(CodexModel.self) private var codex
    @Environment(AppSettings.self) private var settings
    @Environment(NotchState.self) private var state
    @Environment(\.snapshotMode) private var snapshot

    var body: some View {
        let theme = settings.theme
        let u = codex.usage
        Tile {
            if !codex.loaded {
                LoadingPlaceholder(caption: "Loading Codex usage…", theme: theme, ring: true)
            } else if !u.found {
                message(title: "No Codex on this Mac yet",
                        detail: "Perch reads Codex's own session logs in ~/.codex. Run a task in Codex or the ChatGPT app and its usage shows up here.")
            } else if u.primary == nil && u.secondary == nil && u.todayTokens == 0 {
                message(title: "No Codex use this week",
                        detail: "Your limits and tokens show up here after your next Codex task.")
            } else {
                stats(u, theme: theme)
            }
        }
        // The Claude tile turns pages on a swipe; this one doesn't, so swipes here change slides again.
        .onAppear { state.claudeFrame = .zero }
    }

    private func message(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("CODEX").label()
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            Text(detail).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55)).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func stats(_ u: CodexUsage, theme: Theme) -> some View {
        let now = snapshot ? (u.limitsAt ?? Date()) : Date()
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .center, spacing: 14) {
                ring(u.primary, now: now, theme: theme).frame(width: 78, height: 78)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Text(TokenFormat.short(Double(u.todayTokens)))
                            .font(.system(size: 22, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white).contentTransition(.numericText()).fixedSize().layoutPriority(1)
                        Text("today").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
                        Spacer(minLength: 0)
                        if let plan = u.plan { badge(plan.capitalized, help: "Your ChatGPT plan, as Codex reports it") }
                    }
                    HStack(spacing: 10) {
                        stat("5H TOKENS", TokenFormat.short(Double(u.windowTokens)))
                        if let p = u.primary { stat("\(p.name.uppercased()) RESETS", Self.shortReset(p.resetsAt, now: now)) }
                        if let m = u.model { stat("MODEL", m) }
                    }
                }
            }
            Spacer(minLength: 0)
            if let w = u.secondary { bar(w, now: now, theme: theme) }
            footer(u, now: now, theme: theme)
        }
    }

    /// The ring is the short (5-hour) limit: how much of it is used.
    private func ring(_ limit: CodexLimit?, now: Date, theme: Theme) -> some View {
        let used = limit?.used(now: now) ?? 0
        return ZStack {
            ProgressRing(progress: used / 100, theme: theme, lineWidth: 7, warn: used >= 90)
            VStack(spacing: -1) {
                Text("\(Int(used.rounded()))%")
                    .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit()).foregroundStyle(.white)
                Text("\(limit?.name ?? "5h") used").font(.system(size: 9.5, weight: .medium)).foregroundStyle(.white.opacity(0.5))
            }
        }
        .help(limit.map { "Codex's \($0.name) limit: \(Int($0.used(now: now).rounded()))% used. Resets \(Self.resetText($0.resetsAt, now: now))." }
              ?? "No 5-hour limit reported yet")
    }

    private func bar(_ w: CodexLimit, now: Date, theme: Theme) -> some View {
        let used = w.used(now: now)
        return VStack(spacing: 4) {
            HStack {
                Text(w.name.uppercased()).label()
                Spacer()
                Text("\(Int(used.rounded()))% used · resets \(Self.shortReset(w.resetsAt, now: now))")
                    .font(.system(size: 10, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.6))
            }
            GeometryReader { geo in
                Capsule().fill(.white.opacity(0.09))
                    .overlay(alignment: .leading) {
                        Capsule().fill(used >= 90 ? AnyShapeStyle(Color(red: 1, green: 0.74, blue: 0.25)) : AnyShapeStyle(theme.gradient))
                            .frame(width: max(0, geo.size.width * used / 100))
                    }
            }
            .frame(height: 5)
        }
        .help("Codex's \(w.name.lowercased()) limit. Resets \(Self.resetText(w.resetsAt, now: now)).")
    }

    private func footer(_ u: CodexUsage, now: Date, theme: Theme) -> some View {
        HStack(spacing: 5) {
            Circle().fill(u.working ? AnyShapeStyle(theme.gradient) : AnyShapeStyle(Color.white.opacity(0.22))).frame(width: 6, height: 6)
                .phaseAnimator(u.working ? [1.0, 0.35] : [1.0]) { v, o in v.opacity(o) } animation: { _ in .easeInOut(duration: 0.8) }
            Text(u.working ? "Codex is working" : u.limitsAt.map { "Limits as of \(Self.ago($0, now: now))" } ?? "No limits reported yet")
                .font(.system(size: 10.5)).foregroundStyle(.white.opacity(0.5)).lineLimit(1)
        }
    }

    private func badge(_ text: String, help: String) -> some View {
        Text(text)
            .font(.system(size: 9.5, weight: .semibold)).foregroundStyle(.white.opacity(0.75))
            .lineLimit(1).padding(.horizontal, 6).frame(height: 17)
            .background(Capsule().fill(.white.opacity(0.09)))
            .help(help)
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).label().lineLimit(1)
            Text(value).font(.system(size: 11.5, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white.opacity(0.88)).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    // MARK: Times

    /// "2h 10m", "Tue", "now".
    static func shortReset(_ d: Date, now: Date) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "now" }
        if s < 3600 { return "\(max(1, Int(s / 60)))m" }
        if s < 86_400 { return "\(Int(s / 3600))h \(Int(s.truncatingRemainder(dividingBy: 3600) / 60))m" }
        return d.formatted(.dateTime.weekday(.abbreviated))
    }

    /// "in 2h 10m (4:30 PM)", "Tue 9:00 AM".
    static func resetText(_ d: Date, now: Date) -> String {
        let s = d.timeIntervalSince(now)
        if s <= 0 { return "already (run Codex to refresh)" }
        if s < 86_400 { return "in \(shortReset(d, now: now)) (\(d.formatted(date: .omitted, time: .shortened)))" }
        return d.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }

    static func ago(_ d: Date, now: Date) -> String {
        let s = now.timeIntervalSince(d)
        if s < 90 { return "just now" }
        if s < 3600 { return "\(Int(s / 60))m ago" }
        if s < 86_400 { return "\(Int(s / 3600))h ago" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
}
