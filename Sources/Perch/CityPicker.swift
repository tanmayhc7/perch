import AppKit
import SwiftUI

/// What the city dialog is working on: the text typed, the suggestions for it and which one is lit.
@MainActor @Observable
final class CityPickerModel {
    var query = "" { didSet { if query != oldValue { queryChanged() } } }
    private(set) var suggestions: [CitySuggestion] = []
    private(set) var searching = false
    private(set) var highlighted = 0
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored private var remote: Task<Void, Never>?

    var choice: CitySuggestion? { suggestions.indices.contains(highlighted) ? suggestions[highlighted] : nil }
    var noMatch: Bool { query.trimmingCharacters(in: .whitespaces).count >= 2 && suggestions.isEmpty && !searching }

    func move(_ delta: Int) {
        guard !suggestions.isEmpty else { return }
        highlighted = max(0, min(suggestions.count - 1, highlighted + delta))
        onChange()
    }

    func highlight(_ i: Int) { if suggestions.indices.contains(i) { highlighted = i; onChange() } }

    /// Suggestions from the built-in list show at once. For something it doesn't know (a town, a district) or a spelling it
    /// can't place, open-meteo.com's search is asked too, a moment after typing stops.
    private func queryChanged() {
        remote?.cancel()
        let text = query.trimmingCharacters(in: .whitespaces)
        let local = CityList.search(text)
        suggestions = local
        highlighted = 0
        searching = false
        onChange()
        guard text.count >= 3, local.count < 4 else { return }
        searching = true
        remote = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            let found = await WeatherModel.search(text, count: 6, countryCode: nil)
            guard !Task.isCancelled, let self, self.query.trimmingCharacters(in: .whitespaces) == text else { return }
            self.searching = false
            self.merge(found)
        }
    }

    /// Direct matches from the built-in list first (the web's version of the same city replaces it, since it comes with
    /// coordinates), then the web's results that start with what was typed, then the built-in near misses, then the web's
    /// others. Without repeats. So typing "Mapusa" lists Mapusa, not Madurai.
    private func merge(_ found: [CitySuggestion]) {
        func key(_ s: CitySuggestion) -> String { CityList.normalize(s.name) + "|" + s.countryCode }
        let typed = CityList.normalize(query)
        let web = Dictionary(found.map { (key($0), $0) }, uniquingKeysWith: { first, _ in first })
        let local = suggestions.map { s -> CitySuggestion in var w = web[key(s)] ?? s; w.isGuess = s.isGuess; return w }
        let known = Set(local.map(key))
        let others = found.filter { !known.contains(key($0)) }
        let webDirect = others.filter { CityList.normalize($0.name).hasPrefix(typed) }
        let webRest = others.filter { !CityList.normalize($0.name).hasPrefix(typed) }
        var ordered: [CitySuggestion] = []
        for s in local.filter({ !$0.isGuess }) + webDirect + local.filter({ $0.isGuess }) + webRest where !ordered.contains(where: { key($0) == key(s) }) {
            ordered.append(s)
        }
        suggestions = Array(ordered.prefix(6))
        if !suggestions.indices.contains(highlighted) { highlighted = 0 }
        onChange()
    }

    /// Development: what the list holds, as text.
    var summary: String { "suggestions=\(suggestions.map { "\($0.name)/\($0.countryCode)\($0.isGuess ? "?" : "")" }) searching=\(searching) noMatch=\(noMatch)" }
}

/// The window for choosing a city: type, see matching cities (typos forgiven), pick one. It is an ordinary window, not an
/// alert: while an alert is up the app's background work stops, and the search on open-meteo.com would never come back.
@MainActor
final class CityPickerController: NSObject, NSWindowDelegate {
    private static var active: CityPickerController?

    let model = CityPickerModel()
    private let panel: NSPanel
    private var completion: ((CitySuggestion?) -> Void)?
    private var finished = false

    /// Opens the window; `completion` gets the city picked, or nil if it was cancelled or closed.
    static func present(current: String?, typing: String = "", completion: @escaping (CitySuggestion?) -> Void) {
        active?.finish(nil)
        let c = CityPickerController(current: current, completion: completion)
        active = c
        if !typing.isEmpty { c.model.query = typing }
        c.show()
    }

    private init(current: String?, completion: @escaping (CitySuggestion?) -> Void) {
        self.completion = completion
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 372), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = "Weather"
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView: CityPickerView(model: model, current: current, finish: { [weak self] pick in self?.finish(pick) }))
    }

    private func show() {
        // The notch gets out of the way (and stays closed) while this window is up.
        NotchState.dialogBegan()
        panel.center()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    fileprivate func finish(_ pick: CitySuggestion?) {
        guard !finished else { return }
        finished = true
        panel.delegate = nil
        panel.close()
        NotchState.dialogEnded()
        if Self.active === self { Self.active = nil }
        let done = completion
        completion = nil
        done?(pick)
    }

    func windowWillClose(_ notification: Notification) { finish(nil) }

    /// Development: the window with some text typed, after `wait` seconds its suggestion list is logged and a picture of it saved.
    static func debugShow(typing text: String, to url: URL, wait: Double) {
        present(current: nil, typing: text) { _ in }
        guard let c = active else { return }
        let shoot = Timer(timeInterval: wait, repeats: false) { _ in
            MainActor.assumeIsolated {
                if let path = ProcessInfo.processInfo.environment["PERCH_DEBUG_LOG"], let h = FileHandle(forWritingAtPath: path) ?? { FileManager.default.createFile(atPath: path, contents: nil); return FileHandle(forWritingAtPath: path) }() {
                    h.seekToEndOfFile(); h.write(Data("citypicker \"\(text)\": \(c.model.summary)\n".utf8)); try? h.close()
                }
                if let img = CGWindowListCreateImage(.null, .optionIncludingWindow, CGWindowID(c.panel.windowNumber), [.boundsIgnoreFraming]) {
                    try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
                }
                c.finish(nil)
            }
        }
        RunLoop.main.add(shoot, forMode: .common)
    }
}

enum CityPicker {
    /// Opens the city window; `completion` gets the pick (or nil).
    @MainActor static func choose(current: String?, completion: @escaping (CitySuggestion?) -> Void) {
        CityPickerController.present(current: current, completion: completion)
    }
}

private struct CityPickerView: View {
    var model: CityPickerModel
    var current: String?
    var finish: (CitySuggestion?) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var m = model
        VStack(alignment: .leading, spacing: 10) {
            Text("Weather for which city?").font(.headline)
            Text("Start typing and pick a city from the list; typos are fine. For places Perch doesn't list, what you type is searched on open-meteo.com.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField(current.map { "City (now \($0))" } ?? "City, e.g. Pune", text: $m.query)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { if let c = model.choice { finish(c) } }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
            ZStack(alignment: .topLeading) {
                if model.suggestions.isEmpty {
                    Text(hint).font(.callout).foregroundStyle(.secondary).padding(.horizontal, 4).padding(.top, 2)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(model.suggestions.enumerated()), id: \.element.id) { i, s in
                            row(s, lit: i == model.highlighted)
                                .onTapGesture(count: 2) { finish(s) }
                                .onTapGesture { model.highlight(i) }
                        }
                    }
                }
            }
            .frame(height: 6 * 36, alignment: .top)
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Use this city") { if let c = model.choice { finish(c) } }
                    .keyboardShortcut(.defaultAction).disabled(model.choice == nil)
            }
        }
        .padding(16)
        .frame(width: 372)
        .onAppear { focused = true }
    }

    private var hint: String {
        if model.searching { return "Searching…" }
        if model.noMatch { return "No match. Check the spelling, or try a bigger city nearby." }
        return "Try “Pune”, “London” or “San Francisco”."
    }

    private func row(_ s: CitySuggestion, lit: Bool) -> some View {
        HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                Text(s.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                Text(s.subtitle).font(.system(size: 11)).foregroundStyle(lit ? Color.white.opacity(0.85) : Color.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(lit ? Color.white : Color.primary)
        .padding(.horizontal, 8).frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(lit ? Color.accentColor : Color.clear))
        .contentShape(Rectangle())
    }
}
