import Foundation

/// One plan window, as a percent already used (0–100).
struct UsageWindow: Equatable {
    var percent: Double
    var resetsAt: Date?
    /// Short name of the window: "5h", "week".
    var label: String
}

/// The latest plan usage NotchBot could read for one harness.
struct PlanUsage: Identifiable, Equatable {
    let harness: Harness
    var windows: [UsageWindow]
    /// Extra bit that fits on the row, such as "Pro · $145".
    var note: String?
    /// When the harness itself recorded this snapshot.
    var asOf: Date

    var id: String { harness.rawValue }

    /// Windows that have not reset yet, hottest first.
    func live(now: Date) -> PlanUsage? {
        let open = windows.filter { $0.resetsAt.map { $0 > now } ?? true }
        guard !open.isEmpty else { return nil }
        var copy = self
        copy.windows = open.sorted { a, b in
            if a.percent != b.percent { return a.percent > b.percent }
            return (a.resetsAt ?? .distantFuture) < (b.resetsAt ?? .distantFuture)
        }
        return copy
    }
}

/// Reads plan usage the harnesses already write locally. Never calls their APIs.
///
/// - Claude Code caches the account snapshot in `~/.claude.json` (`cachedUsageUtilization`).
///   The desktop app also appends newer samples to `plan-usage-history.json`.
/// - Codex appends `rate_limits` on every `token_count` event in the rollout.
/// - When the VibeTV companion has a newer `provider-snapshots.json`, that reading
///   wins. It is the only local place Grok Build's plan percent is written down.
final class PlanUsageMonitor {
    private let claudeURL = FileUtil.home.appendingPathComponent(".claude.json")
    private let claudeHistoryURL = FileUtil.home.appendingPathComponent("Library/Application Support/Claude/plan-usage-history.json")
    private let codexRoot = FileUtil.home.appendingPathComponent(".codex/sessions")
    private let snapshotURL = FileUtil.home.appendingPathComponent("Library/Application Support/codexbar-display/provider-snapshots.json")

    private var claudeMtime: Date?
    private var claudeCache: PlanUsage?
    private var historyMtime: Date?
    private var historyCache: PlanUsage?
    private var codexChecked: Date?
    private var limitReads: [URL: (mtime: Date, plan: PlanUsage?)] = [:]
    private var codexCache: PlanUsage?
    private var snapshotMtime: Date?
    private var snapshotPlans: [Harness: PlanUsage] = [:]

    func poll(now: Date) -> [PlanUsage] {
        let snap = snapshot()
        var plans: [PlanUsage] = []
        if let claude = freshest(snap[.claude], claude(now: now))?.live(now: now) { plans.append(claude) }
        if let codex = freshest(snap[.codex], codex(now: now))?.live(now: now) { plans.append(codex) }
        if let grokBuild = snap[.grokBuild]?.live(now: now) { plans.append(grokBuild) }
        return plans
    }

    /// The reading recorded later. A reset that has already passed loses to a newer sample.
    private func freshest(_ a: PlanUsage?, _ b: PlanUsage?) -> PlanUsage? {
        switch (a, b) {
        case let (a?, b?): return a.asOf >= b.asOf ? a : b
        case let (a?, nil): return a
        case let (nil, b?): return b
        default: return nil
        }
    }

    // MARK: - Claude

    private func claude(now: Date) -> PlanUsage? {
        guard let mtime = FileUtil.mtime(claudeURL) else { return claudeHistory() }
        if mtime == claudeMtime { return freshest(claudeCache, claudeHistory()) }
        claudeMtime = mtime
        guard let data = try? Data(contentsOf: claudeURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let cache = root["cachedUsageUtilization"] as? [String: Any],
              let util = cache["utilization"] as? [String: Any] else {
            return freshest(claudeCache, claudeHistory())
        }
        var windows: [UsageWindow] = []
        if let w = Self.window(util["five_hour"], label: "5h", percentKey: "utilization") { windows.append(w) }
        if let w = Self.window(util["seven_day"], label: "week", percentKey: "utilization") { windows.append(w) }
        guard !windows.isEmpty else {
            claudeCache = nil
            return claudeHistory()
        }
        let asOf = Self.date(from: cache["fetchedAtMs"]) ?? mtime
        let plan = PlanUsage(harness: .claude, windows: windows, note: nil, asOf: asOf)
        claudeCache = plan
        return freshest(plan, claudeHistory())
    }

    /// Desktop samples (`fh` = 5h, `sd` = week). Newer than `~/.claude.json` after a reset
    /// the CLI cache has not heard about.
    private func claudeHistory() -> PlanUsage? {
        guard let mtime = FileUtil.mtime(claudeHistoryURL) else { return nil }
        if mtime == historyMtime { return historyCache }
        historyMtime = mtime
        guard let data = try? Data(contentsOf: claudeHistoryURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let samples = root["samples"] as? [[String: Any]],
              let last = samples.last,
              let usage = last["u"] as? [String: Any] else {
            historyCache = nil
            return nil
        }
        var windows: [UsageWindow] = []
        if let percent = Self.number(usage["fh"]) {
            windows.append(UsageWindow(percent: min(max(percent, 0), 100), resetsAt: nil, label: "5h"))
        }
        if let percent = Self.number(usage["sd"]) {
            windows.append(UsageWindow(percent: min(max(percent, 0), 100), resetsAt: nil, label: "week"))
        }
        guard !windows.isEmpty else {
            historyCache = nil
            return nil
        }
        let asOf = Self.date(from: last["t"]) ?? mtime
        let plan = PlanUsage(harness: .claude, windows: windows, note: nil, asOf: asOf)
        historyCache = plan
        return plan
    }

    // MARK: - Codex

    private func codex(now: Date) -> PlanUsage? {
        if let codexChecked, now.timeIntervalSince(codexChecked) < 8 { return codexCache }
        codexChecked = now

        let files = recentRollouts(now: now)
        var reads: [URL: (mtime: Date, plan: PlanUsage?)] = [:]

        // A file touched today can still end with last week's limits. Keep the
        // newest event, not the newest file.
        var best: PlanUsage?
        for (url, mtime) in files.prefix(8) {
            let plan = limitReads[url]?.mtime == mtime ? limitReads[url]?.plan : latestLimits(in: url)
            reads[url] = (mtime, plan)
            guard let found = plan else { continue }
            if best == nil || found.asOf > best!.asOf { best = found }
        }
        limitReads = reads
        if let best { codexCache = best }
        return codexCache
    }

    /// Today's rollout folder and the six before it. A weekly window can still be
    /// the latest news after a quiet day.
    private func recentRollouts(now: Date) -> [(URL, Date)] {
        let cal = Calendar.current
        var files: [(URL, Date)] = []
        for offset in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: -offset, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let path = String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!)
            let dir = codexRoot.appendingPathComponent(path)
            let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            for url in items where url.pathExtension == "jsonl" {
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { continue }
                files.append((url, date))
            }
        }
        return files.sorted { $0.1 > $1.1 }
    }

    /// The last `rate_limits` object in the tail of a rollout.
    private func latestLimits(in url: URL) -> PlanUsage? {
        for bytes in FileUtil.reverseLines(url, bytes: 256 * 1024) {
            let line = String(decoding: bytes, as: UTF8.self)
            guard line.contains("\"rate_limits\""), line.contains("token_count"),
                  let obj = FileUtil.json(bytes),
                  let payload = obj["payload"] as? [String: Any],
                  payload["type"] as? String == "token_count",
                  let limits = payload["rate_limits"] as? [String: Any] else { continue }

            var windows: [UsageWindow] = []
            if let w = Self.window(limits["primary"], label: "week", percentKey: "used_percent") { windows.append(w) }
            if let w = Self.window(limits["secondary"], label: "5h", percentKey: "used_percent") { windows.append(w) }
            guard !windows.isEmpty else { continue }

            let asOf = FileUtil.date(obj["timestamp"] as? String) ?? FileUtil.mtime(url) ?? Date()
            return PlanUsage(harness: .codex, windows: windows, note: Self.codexNote(limits), asOf: asOf)
        }
        return nil
    }

    // MARK: - Companion snapshot

    /// VibeTV writes one reading per provider. Grok Build never writes its own.
    private func snapshot() -> [Harness: PlanUsage] {
        guard let mtime = FileUtil.mtime(snapshotURL) else { return [:] }
        if mtime == snapshotMtime { return snapshotPlans }
        snapshotMtime = mtime
        guard let data = try? Data(contentsOf: snapshotURL),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let providers = root["providers"] as? [[String: Any]] else {
            return snapshotPlans
        }
        var plans: [Harness: PlanUsage] = [:]
        for provider in providers {
            guard let name = provider["provider"] as? String,
                  let harness = Harness.named(name) else { continue }
            let asOf = FileUtil.date(provider["collectedAt"] as? String) ?? mtime
            let windows = Self.snapshotWindows(provider, asOf: asOf)
            guard !windows.isEmpty else { continue }
            let note = (provider["meta"] as? [String: Any]).flatMap { Self.snapshotNote($0["Plan"] as? String) }
            plans[harness] = PlanUsage(harness: harness, windows: windows, note: note, asOf: asOf)
        }
        snapshotPlans = plans
        return plans
    }

    /// Windows from the companion snapshot. `ResetSec` is seconds after `collectedAt`.
    private static func snapshotWindows(_ provider: [String: Any], asOf: Date) -> [UsageWindow] {
        let meta = provider["meta"] as? [String: Any]
        let raw = (meta?["Windows"] as? [[String: Any]]) ?? (meta?["windows"] as? [[String: Any]]) ?? []
        var windows: [UsageWindow] = []
        for item in raw {
            let id = ((item["ID"] as? String) ?? (item["id"] as? String) ?? "").lowercased()
            let name = ((item["Label"] as? String) ?? (item["label"] as? String) ?? "").lowercased()
            guard let percent = number(item["UsedPercent"] ?? item["usedPercent"] ?? item["percent"]) else { continue }
            if (id.contains("fable") || name.contains("fable") || name.contains("only")), percent <= 0 { continue }
            let minutes = (item["WindowMinutes"] as? NSNumber)?.intValue
                ?? (item["windowMinutes"] as? NSNumber)?.intValue
            let reset = (item["ResetSec"] as? NSNumber)?.doubleValue
                ?? (item["resetSec"] as? NSNumber)?.doubleValue
            let resetsAt = reset.map { asOf.addingTimeInterval($0) }
            windows.append(UsageWindow(
                percent: min(max(percent, 0), 100),
                resetsAt: resetsAt,
                label: snapshotLabel(id: id, name: name, minutes: minutes)
            ))
        }
        // "Total" repeats the Grok Build plan window. Keep the plan bar.
        if let plan = windows.first(where: { $0.label == "plan" }),
           windows.contains(where: { $0.label == "all" && abs($0.percent - plan.percent) < 1 }) {
            windows.removeAll { $0.label == "all" }
        }
        return windows
    }

    private static func snapshotLabel(id: String, name: String, minutes: Int?) -> String {
        let key = id + " " + name
        if key.contains("third") { return "3rd" }
        if Harness.named(name) == .grokBuild { return "plan" }
        if key.contains("grok") { return "grok" }
        if key.contains("fable") { return "fable" }
        if name == "total" { return "all" }
        if name == "session" { return "5h" }
        if name == "weekly" { return "week" }
        if let minutes { return label(minutes: minutes) }
        return "week"
    }

    private static func snapshotNote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for prefix in ["cursor ", "grok build "] where trimmed.lowercased().hasPrefix(prefix) {
            return String(trimmed.dropFirst(prefix.count))
        }
        return trimmed
    }

    // MARK: - Parsing

    /// A window object. Claude uses `utilization` and an ISO `resets_at`; Codex uses
    /// `used_percent`, `window_minutes` and a unix `resets_at`.
    private static func window(_ raw: Any?, label fallback: String, percentKey: String) -> UsageWindow? {
        guard let d = raw as? [String: Any], let percent = number(d[percentKey]) else { return nil }
        let label = (d["window_minutes"] as? NSNumber).map { Self.label(minutes: $0.intValue) } ?? fallback
        return UsageWindow(percent: min(max(percent, 0), 100), resetsAt: date(from: d["resets_at"]), label: label)
    }

    private static func label(minutes: Int) -> String {
        if minutes <= 360 { return "5h" }
        if minutes <= 1_500 { return "day" }
        if minutes <= 11_000 { return "week" }
        return "month"
    }

    private static func codexNote(_ limits: [String: Any]) -> String? {
        var parts: [String] = []
        if let name = planName(limits["plan_type"] as? String) { parts.append(name) }
        if let credits = limits["credits"] as? [String: Any],
           credits["has_credits"] as? Bool == true,
           credits["unlimited"] as? Bool != true,
           let balance = credits["balance"] as? String,
           let money = money(balance) {
            parts.append(money)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func planName(_ raw: String?) -> String? {
        switch raw?.lowercased() {
        case "prolite", "pro": return "Pro"
        case "plus": return "Plus"
        case "team": return "Team"
        case "business", "enterprise": return "Business"
        case "free": return "Free"
        case "pro_plus", "proplus": return "Pro+"
        case "max": return "Max"
        default: return nil
        }
    }

    private static func money(_ raw: String) -> String? {
        guard let n = Double(raw) else { return nil }
        if abs(n - n.rounded()) < 0.05 || n >= 100 { return "$\(Int(n.rounded()))" }
        return String(format: "$%.2f", n)
    }

    private static func number(_ raw: Any?) -> Double? {
        (raw as? NSNumber)?.doubleValue
    }

    /// Claude sends ISO-8601 (sometimes with more than three fraction digits) or epoch millis.
    /// Codex sends epoch seconds.
    private static func date(from raw: Any?) -> Date? {
        if let n = raw as? NSNumber {
            let v = n.doubleValue
            guard v > 0 else { return nil }
            return Date(timeIntervalSince1970: v > 10_000_000_000 ? v / 1000 : v)
        }
        guard let s = raw as? String else { return nil }
        if let d = FileUtil.date(s) { return d }
        guard let dot = s.firstIndex(of: "."),
              let endFrac = s[s.index(after: dot)...].firstIndex(where: { !$0.isNumber }) else { return nil }
        let frac = s[s.index(after: dot)..<endFrac]
        let ms = String(frac.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)
        return FileUtil.date(String(s[..<dot]) + "." + ms + String(s[endFrac...]))
    }
}
