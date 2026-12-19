import AppKit
import ServiceManagement
import SwiftUI

/// Where the notch is on the screen, or where the pill goes on a Mac without one.
struct NotchGeometry: Equatable {
    var width: CGFloat
    var height: CGFloat
    var hasNotch: Bool
    /// The notch's horizontal centre, in screen coordinates.
    var midX: CGFloat
    /// The top of the screen, in screen coordinates.
    var top: CGFloat

    static let sample = NotchGeometry(width: 185, height: 32, hasNotch: true, midX: 640, top: 832)

    static func detect() -> (screen: NSScreen?, geometry: NotchGeometry) {
        // The built-in display's notch if there is one; otherwise the primary display (the one with the
        // menu bar). Not `NSScreen.main`: that follows keyboard focus from screen to screen.
        let screen = NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.screens.first
        guard let screen else { return (nil, .sample) }
        let f = screen.frame
        if screen.safeAreaInsets.top > 0, let l = screen.auxiliaryTopLeftArea, let r = screen.auxiliaryTopRightArea {
            let w = f.width - l.width - r.width
            return (screen, NotchGeometry(width: w, height: screen.safeAreaInsets.top, hasNotch: true,
                                          midX: f.minX + l.width + w / 2, top: f.maxY))
        }
        // No notch: a small pill in the middle of the menu bar.
        let bar = max(24, f.maxY - screen.visibleFrame.maxY)
        return (screen, NotchGeometry(width: 180, height: min(bar, 30), hasNotch: false, midX: f.midX, top: f.maxY))
    }
}

/// A message that slides out of the notch for a few seconds.
struct Toast: Identifiable, Equatable {
    let id = UUID()
    var symbol: String
    var tint: ToastTint = .accent
    var title: String
    var subtitle: String?
    var actionTitle: String?
    var action: (@MainActor () -> Void)?
    var seconds: Double = 5

    enum ToastTint { case accent, warning, danger, calm }

    static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

@MainActor @Observable
final class NotchState {
    enum Mode { case collapsed, expanded }

    var mode: Mode = .collapsed
    /// Files are being dragged near the notch.
    var dropMode = false
    /// Files are being dragged somewhere on screen: the closed notch says it takes drops.
    var dragHint = false
    var toast: Toast?
    private var queue: [Toast] = []
    /// The toast taken off the queue and due on screen after the gap between two toasts.
    private var pending: Toast?
    /// Keeps the notch open (the prompt field has focus, a menu is open, an answer is showing).
    var pinned = false
    var geometry: NotchGeometry
    var showingAnswer = false
    /// The panel has keyboard focus (the prompt is being typed in).
    var hasKeyboard = false
    /// The person clicked inside the open notch (or is typing in it). In the Glass theme the tiles turn
    /// solid then, so what's being used is easy to read; the notch around them stays glass. Cleared on close.
    var engaged = false
    /// Which slide of the open notch is showing (see `Slide`). Swiping sideways with two fingers changes it.
    var slide: Slide = .home
    /// The music tile's rectangle in the panel (top-left origin): sideways swipes there turn its own pages.
    @ObservationIgnored var musicFrame: CGRect = .zero
    /// The Claude tile's rectangle, likewise (it pages between usage and budget settings).
    @ObservationIgnored var claudeFrame: CGRect = .zero
    /// Which page the Claude tile shows: "stats" or "budget".
    var claudePage = "stats"

    /// Set by the controller: views call these instead of changing `mode` themselves.
    @ObservationIgnored var expandAction: () -> Void = {}
    @ObservationIgnored var collapseAction: () -> Void = {}
    @ObservationIgnored var focusPromptAction: () -> Void = {}

    init(geometry: NotchGeometry) { self.geometry = geometry }

    /// Set by the controller: closes the notch and keeps it closed while a dialog is up, then lets it open again.
    @MainActor static var dialogBegan: () -> Void = {}
    @MainActor static var dialogEnded: () -> Void = {}

    /// Runs a dialog (an alert, an open panel). The notch's panel floats above dialogs and is still taking clicks over the
    /// part of the screen a dialog opens on, so a click on the dialog's button reached the panel instead and did nothing
    /// until the notch had been closed by clicking elsewhere. The notch is closed first and stays closed until the dialog is done.
    @MainActor static func runDialog<T>(_ show: () -> T) -> T {
        dialogBegan()
        defer { dialogEnded() }
        return show()
    }

    var isExpanded: Bool { mode == .expanded }

    func push(_ t: Toast) {
        // A burst (several sessions finishing at once) shouldn't keep the notch talking for a minute.
        if toast?.title == t.title || pending?.title == t.title || queue.contains(where: { $0.title == t.title }) { return }
        // Not while another toast is on, or is about to be (in the short gap after one ends): it waits its turn.
        if toast == nil && pending == nil { show(t) } else if queue.count < 3 { queue.append(t) }
    }

    private func show(_ t: Toast) {
        toast = t
        let id = t.id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(t.seconds))
            if self.toast?.id == id { self.dismissToast() }
        }
    }

    func dismissToast() {
        toast = nil
        // One hand-off at a time. `pending` holds the next toast through the 450 ms gap, so a toast pushed in the
        // gap queues behind it instead of showing at once and being overwritten.
        guard pending == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        pending = next
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            self.pending = nil
            if self.toast == nil { self.show(next) } else { self.queue.insert(next, at: 0) }
        }
    }
}

enum Theme: String, CaseIterable, Identifiable {
    /// Colours taken from the wallpaper behind the notch (see `AutoPalette`).
    /// Clear Liquid Glass over the desktop, with the wallpaper's colours.
    case auto, glass, ember, aurora, graphite
    var id: String { rawValue }
    var name: String {
        switch self {
        case .auto: "Auto (matches wallpaper)"
        case .glass: "Glass (see-through)"
        default: rawValue.capitalized
        }
    }
    /// Takes its colours from the wallpaper (see `AutoPalette`).
    var followsWallpaper: Bool { self == .auto || self == .glass }

    /// Main accent: rings, glows, the prompt spark.
    @MainActor var accent: Color {
        switch self {
        case .auto, .glass: AutoPalette.shared.accent
        case .ember: Color(red: 1.00, green: 0.55, blue: 0.32)
        case .aurora: Color(red: 0.36, green: 0.93, blue: 0.80)
        case .graphite: Color(white: 0.92)
        }
    }
    /// Second stop of every gradient.
    @MainActor var accent2: Color {
        switch self {
        case .auto, .glass: AutoPalette.shared.accent2
        case .ember: Color(red: 1.00, green: 0.30, blue: 0.45)
        case .aurora: Color(red: 0.55, green: 0.45, blue: 1.00)
        case .graphite: Color(white: 0.55)
        }
    }
    @MainActor var gradient: LinearGradient {
        LinearGradient(colors: [accent, accent2], startPoint: .leading, endPoint: .trailing)
    }
}

@MainActor @Observable
final class AppSettings {
    private let d: UserDefaults

    var theme: Theme {
        didSet {
            d.set(theme.rawValue, forKey: "theme")
            d.set(true, forKey: "themeChosen")
            if theme.followsWallpaper { AutoPalette.shared.update() }
        }
    }
    /// The person picked a theme in the menu (rather than keeping the default).
    var themeChosen: Bool { d.bool(forKey: "themeChosen") }
    var hoverToExpand: Bool { didSet { d.set(hoverToExpand, forKey: "hoverToExpand") } }
    var finishAlerts: Bool { didSet { d.set(finishAlerts, forKey: "finishAlerts") } }
    /// Whose usage the first tile shows: Claude Code (token-meter) or Codex.
    var usageSource: UsageSource { didSet { d.set(usageSource.rawValue, forKey: "usageSource") } }
    var promptModel: String { didSet { d.set(promptModel, forKey: "promptModel") } }
    /// Turn on Do Not Disturb while the focus timer runs (through the Perch Focus shortcuts).
    var focusDND: Bool { didSet { d.set(focusDND, forKey: "focusDND") } }
    /// Tell the person when a newer release is out (a once-a-day check with GitHub). On unless switched off.
    var updateNotices: Bool { didSet { d.set(updateNotices, forKey: "updateNotices") } }
    /// The widgets in the Nest, by `Widget` raw value. New widgets start off: some read your clipboard, GitHub or
    /// location, which should only happen once you've asked for them.
    var enabledWidgets: Set<String> { didSet { d.set(Array(enabledWidgets).sorted(), forKey: "enabledWidgets") } }
    /// The Scratchpad widget's text.
    var scratchpad: String { didSet { d.set(Self.capScratchpad(scratchpad), forKey: "scratchpad") } }
    /// The most the Scratchpad keeps. The editor stops at it (it types through `capScratchpad`), so what is shown is what is saved.
    static let scratchpadLimit = 20_000
    static func capScratchpad(_ text: String) -> String { String(text.prefix(scratchpadLimit)) }
    /// The Quick links tile's shortcuts (at most `QuickLink.limit`).
    var quickLinks: [QuickLink] { didSet { d.set(try? JSONEncoder().encode(quickLinks), forKey: "quickLinks") } }
    var launchAtLogin: Bool {
        didSet {
            guard !syncingLogin, persist else { return }
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch { NSLog("Perch: launch at login: \(error)") }
            // Registration can fail (an app run from Downloads or a translocated copy): show the real state.
            let actual = SMAppService.mainApp.status == .enabled
            if actual != launchAtLogin { syncingLogin = true; launchAtLogin = actual; syncingLogin = false }
        }
    }
    @ObservationIgnored private var syncingLogin = false
    private let persist: Bool

    /// `persist: false` (snapshots) keeps changes in memory only.
    init(persist: Bool = true) {
        self.persist = persist
        d = persist ? .standard : UserDefaults(suiteName: "perch.snapshots")!
        d.register(defaults: ["theme": Theme.auto.rawValue, "hoverToExpand": true, "finishAlerts": true, "promptModel": "haiku", "updateNotices": true])
        theme = Theme(rawValue: d.string(forKey: "theme") ?? "") ?? .auto
        hoverToExpand = d.bool(forKey: "hoverToExpand")
        finishAlerts = d.bool(forKey: "finishAlerts")
        usageSource = UsageSource(rawValue: d.string(forKey: "usageSource") ?? "") ?? .claude
        focusDND = d.bool(forKey: "focusDND")
        updateNotices = d.bool(forKey: "updateNotices")
        // Before widgets could be chosen one by one, the calendar and links were on unless switched off.
        let switchedOff = Set(d.stringArray(forKey: "disabledWidgets") ?? [])
        enabledWidgets = Set(d.stringArray(forKey: "enabledWidgets")
                             ?? [Widget.calendar, .links].map(\.rawValue).filter { !switchedOff.contains($0) })
        scratchpad = d.string(forKey: "scratchpad") ?? ""
        quickLinks = d.data(forKey: "quickLinks").flatMap { try? JSONDecoder().decode([QuickLink].self, from: $0) } ?? QuickLink.starters
        let model = d.string(forKey: "promptModel") ?? "haiku"
        promptModel = PromptModel.models.contains { $0.id == model } ? model : "haiku"
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
