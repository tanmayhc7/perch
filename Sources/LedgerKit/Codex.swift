import Foundation

/// One of Codex's usage limits as Codex last reported it: the 5-hour or the weekly window.
public struct CodexLimit: Equatable, Sendable {
    public var usedPercent: Double
    public var windowMinutes: Int
    public var resetsAt: Date

    public init(usedPercent: Double, windowMinutes: Int, resetsAt: Date) {
        self.usedPercent = usedPercent; self.windowMinutes = windowMinutes; self.resetsAt = resetsAt
    }

    /// Percent used now: a window that has reset since the report starts again at zero.
    public func used(now: Date) -> Double { resetsAt <= now ? 0 : min(100, max(0, usedPercent)) }

    /// "5h", "Weekly", "24h"…
    public var name: String {
        switch windowMinutes {
        case 10080: "Weekly"
        case let m where m % 1440 == 0: "\(m / 1440)d"
        case let m where m % 60 == 0: "\(m / 60)h"
        default: "\(windowMinutes)m"
        }
    }
}

/// What Perch shows for Codex, read from Codex's own session logs (`~/.codex/sessions`). Nothing is sent anywhere.
public struct CodexUsage: Equatable, Sendable {
    /// Codex has a sessions folder on this Mac.
    public var found = false
    /// The short window (5 hours) and the weekly one, from the newest report.
    public var primary: CodexLimit?
    public var secondary: CodexLimit?
    /// "plus", "pro"…
    public var plan: String?
    /// When Codex reported those limits.
    public var limitsAt: Date?
    /// Tokens Codex used since midnight, and in the last five hours.
    public var todayTokens = 0
    public var windowTokens = 0
    /// The model of the newest turn (review agents left out).
    public var model: String?
    /// A Codex task started and hasn't finished, and its log moved in the last two minutes.
    public var working = false
    public var lastActivity: Date?

    public init() {}
}

/// Reads Codex's session logs, plain `.jsonl` or the `.jsonl.zst` the desktop app writes, and keeps what it
/// learned per file so only new or changed files are read again.
public final class CodexReader: @unchecked Sendable {
    public static var defaultHome: URL {
        if let h = ProcessInfo.processInfo.environment["CODEX_HOME"], !h.isEmpty { return URL(fileURLWithPath: h) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    /// What one session log says.
    struct FileSummary {
        var limits: (CodexLimit?, CodexLimit?, String?, Date)?
        /// (when, tokens) for each model response.
        var tokens: [(Date, Int)] = []
        var model: String?
        var modelAt = Date.distantPast
        var taskOpen = false
        var lastEvent: Date?
    }

    private let home: URL
    private var cache: [String: (Date, Int, FileSummary)] = [:]
    private let lock = NSLock()

    public init(home: URL = CodexReader.defaultHome) { self.home = home }

    public func read(now: Date = Date()) -> CodexUsage {
        lock.lock(); defer { lock.unlock() }
        var usage = CodexUsage()
        let sessions = home.appendingPathComponent("sessions")
        let fm = FileManager.default
        guard fm.fileExists(atPath: sessions.path) else { return usage }
        usage.found = true

        // Logs live in sessions/YYYY/MM/DD by the local date a session started; a week back covers the
        // weekly limit's report and anything still running from before.
        let cal = Calendar.current
        var files: [(URL, Date, Int)] = []
        for back in -1...8 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            guard let y = c.year, let m = c.month, let d = c.day else { continue }
            let dir = sessions.appendingPathComponent(String(format: "%04d/%02d/%02d", y, m, d))
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
            for url in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys)) ?? [] {
                let name = url.lastPathComponent
                guard name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst"),
                      let v = try? url.resourceValues(forKeys: Set(keys)), let mod = v.contentModificationDate else { continue }
                files.append((url, mod, v.fileSize ?? 0))
            }
        }
        // Codex compresses an idle log by writing rollout-X.jsonl.zst and then deleting rollout-X.jsonl. Caught in between,
        // both are there: read one. The plain one if it's newer, since it may still be growing.
        var byStem: [String: (URL, Date, Int)] = [:]
        for f in files {
            let stem = f.0.path.hasSuffix(".zst") ? String(f.0.path.dropLast(4)) : f.0.path
            if let other = byStem[stem] {
                let plainFirst = f.0.pathExtension == "jsonl" ? f : other, zst = f.0.pathExtension == "jsonl" ? other : f
                byStem[stem] = plainFirst.1 > zst.1 ? plainFirst : zst
            } else {
                byStem[stem] = f
            }
        }
        files = byStem.values.sorted { $0.1 > $1.1 }
        let midnight = cal.startOfDay(for: now)
        let windowStart = now.addingTimeInterval(-5 * 3600)
        var seen = Set<String>()
        for (i, (url, mod, size)) in files.enumerated() {
            // Older files only matter for the limits, and once those are found, not at all.
            if i >= 3 && mod < midnight && mod < windowStart && usage.limitsAt != nil { break }
            seen.insert(url.path)
            let summary: FileSummary
            if let c = cache[url.path], c.0 == mod, c.1 == size {
                summary = c.2
            } else {
                guard let s = Self.summarize(url: url) else { continue }
                cache[url.path] = (mod, size, s)
                summary = s
            }
            if let l = summary.limits, l.3 > (usage.limitsAt ?? .distantPast) {
                usage.primary = l.0; usage.secondary = l.1; usage.plan = l.2; usage.limitsAt = l.3
            }
            for (t, n) in summary.tokens {
                if t >= midnight { usage.todayTokens += n }
                if t >= windowStart { usage.windowTokens += n }
            }
            if let last = summary.lastEvent, last > (usage.lastActivity ?? .distantPast) { usage.lastActivity = last }
            if summary.taskOpen && now.timeIntervalSince(mod) < 120 { usage.working = true }
            if usage.model == nil, let m = summary.model { usage.model = m }
        }
        cache = cache.filter { seen.contains($0.key) }
        return usage
    }

    static func summarize(url: URL) -> FileSummary? {
        guard var data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        if url.pathExtension == "zst" {
            // A log still being written may end mid-frame: then nothing from it this time; it's read again once it changes.
            guard let plain = try? Zstd.decompress(data) else { return nil }
            data = plain
        }
        return summarize(data)
    }

    /// Reads the lines that matter: token counts (which carry the limits), turn contexts (the model), and task starts and ends.
    static func summarize(_ data: Data) -> FileSummary {
        var s = FileSummary()
        var lastTotal: Int?
        for line in data.split(separator: 10, omittingEmptySubsequences: true) {
            // Cheap filter before parsing JSON: most lines are messages and tool output.
            guard line.count < 1 << 20,
                  line.range(of: Data("\"token_count\"".utf8)) != nil || line.range(of: Data("\"turn_context\"".utf8)) != nil
                    || line.range(of: Data("\"task_".utf8)) != nil,
                  let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let payload = o["payload"] as? [String: Any] else { continue }
            let when = (o["timestamp"] as? String).flatMap(parseDate)
            let type = o["type"] as? String
            if type == "turn_context" {
                if let m = payload["model"] as? String, !m.contains("auto-review"), let when, when >= s.modelAt { s.model = m; s.modelAt = when }
                continue
            }
            guard type == "event_msg", let kind = payload["type"] as? String else { continue }
            if let when { s.lastEvent = max(s.lastEvent ?? when, when) }
            switch kind {
            case "task_started": s.taskOpen = true
            case "task_complete", "turn_aborted": s.taskOpen = false
            case "token_count":
                guard let when else { continue }
                if let info = payload["info"] as? [String: Any],
                   let total = (info["total_token_usage"] as? [String: Any])?["total_tokens"] as? Int {
                    // The same count is sometimes sent again with fresh limits: count it once.
                    if total != lastTotal, let last = (info["last_token_usage"] as? [String: Any])?["total_tokens"] as? Int {
                        s.tokens.append((when, max(0, last)))
                    }
                    lastTotal = total
                }
                if let rl = payload["rate_limits"] as? [String: Any], (rl["limit_id"] as? String ?? "codex") == "codex" {
                    let p = limit(rl["primary"]), sec = limit(rl["secondary"])
                    if p != nil || sec != nil, when >= (s.limits?.3 ?? .distantPast) {
                        s.limits = (p, sec, rl["plan_type"] as? String, when)
                    }
                }
            default: break
            }
        }
        return s
    }

    private static func limit(_ any: Any?) -> CodexLimit? {
        guard let d = any as? [String: Any], let used = (d["used_percent"] as? NSNumber)?.doubleValue,
              let minutes = (d["window_minutes"] as? NSNumber)?.intValue,
              let reset = (d["resets_at"] as? NSNumber)?.doubleValue else { return nil }
        return CodexLimit(usedPercent: used, windowMinutes: minutes, resetsAt: Date(timeIntervalSince1970: reset))
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso = ISO8601DateFormatter()

    private static func parseDate(_ s: String) -> Date? { isoFractional.date(from: s) ?? iso.date(from: s) }
}
