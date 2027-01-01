import Foundation

enum FileUtil {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    static func mtime(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    static func size(_ url: URL) -> UInt64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Scan backwards in small chunks. Keep only the unread part of one
    /// chunk plus any line spanning chunks. Never decode a split UTF-8 scalar.
    static func reverseLines(_ url: URL, bytes: UInt64) -> AnyIterator<Data> {
        guard bytes > 0, let file = try? FileHandle(forReadingFrom: url),
              var offset = try? file.seekToEnd() else { return AnyIterator { nil } }
        let lower = offset > bytes ? offset - bytes : 0
        // One byte of look-behind distinguishes a full first line from a fragment.
        let stop = lower > 0 ? lower - 1 : 0
        var buffer = Data()
        var end = 0
        return AnyIterator {
            while true {
                if let delimiter = buffer[..<end].lastIndex(of: 10) {
                    let range = (delimiter + 1)..<end
                    end = delimiter
                    if !range.isEmpty { return buffer[range] }
                    continue
                }
                if offset == stop {
                    guard stop == 0, lower == 0, end > 0 else { return nil }
                    defer { end = 0 }
                    return buffer[..<end]
                }
                let length = Int(min(offset - stop, 32 * 1024))
                offset -= UInt64(length)
                do {
                    try file.seek(toOffset: offset)
                    guard var chunk = try file.read(upToCount: length), chunk.count == length else { return nil }
                    if end > 0 { chunk.append(buffer[..<end]) }
                    buffer = chunk
                    end = buffer.count
                } catch { return nil }
            }
        }
    }

    static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Reads the first line of a file (stopping after `limit` bytes).
    static func firstLine(_ url: URL, limit: Int = 2_000_000) -> String? {
        guard let h = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? h.close() }
        var buffer = Data()
        while buffer.count < limit {
            guard let chunk = try? h.read(upToCount: 64 * 1024), !chunk.isEmpty else { break }
            if let nl = chunk.firstIndex(of: 0x0A) {
                buffer.append(chunk[chunk.startIndex..<nl])
                return String(data: buffer, encoding: .utf8)
            }
            buffer.append(chunk)
        }
        return String(data: buffer, encoding: .utf8)
    }

    static func json(_ line: Substring) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func isAlive(_ pid: pid_t) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    private static let iso = ISO8601DateFormatter()

    static func date(_ s: String?) -> Date? {
        guard let s else { return nil }
        return isoFrac.date(from: s) ?? iso.date(from: s)
    }
}

/// Turns raw tool calls into short, human "what is it doing" lines.
enum ActivityText {
    /// `cd /long/path && swift test` → `swift test`; home directory → `~`.
    static func shortCommand(_ raw: String) -> String {
        var c = raw.components(separatedBy: "\n").first ?? raw
        if c.hasPrefix("cd ") {
            let seps = [" && ", "; "].compactMap { c.range(of: $0) }.sorted { $0.lowerBound < $1.lowerBound }
            if let r = seps.first { c = String(c[r.upperBound...]) }
        }
        c = c.replacingOccurrences(of: FileUtil.home.path, with: "~")
        return c.clipped(70)
    }

    static func tool(_ rawName: String, input: [String: Any]?) -> String {
        let name = rawName
        let i = input ?? [:]
        func str(_ k: String) -> String? { i[k] as? String }
        func file(_ k: String) -> String? { str(k).map { $0.lastPathComponent } }

        switch name.lowercased() {
        case "bash", "shell", "exec_command", "run_terminal_cmd", "terminal":
            if let c = str("command") ?? str("cmd") { return "$ " + shortCommand(c) }
            return "Running a command"
        case "edit", "multiedit", "str_replace", "edit_file", "search_replace", "apply_patch":
            if let f = file("file_path") ?? file("path") ?? file("target_file") { return "Editing \(f)" }
            return "Patching files"
        case "write", "write_file", "create_file":
            if let f = file("file_path") ?? file("path") { return "Writing \(f)" }
            return "Writing a file"
        case "read", "read_file", "view":
            if let f = file("file_path") ?? file("path") ?? file("target_file") { return "Reading \(f)" }
            return "Reading files"
        case "grep", "glob", "codebase_search", "file_search", "grep_search", "list_dir", "ls":
            if let p = str("pattern") ?? str("query") { return "Searching “\(p.clipped(40))”" }
            return "Searching the codebase"
        case "webfetch", "web_fetch", "websearch", "web_search":
            if let q = str("query") ?? str("url") { return "Browsing \(q.clipped(50))" }
            return "Browsing the web"
        case "agent", "task", "spawn_agent":
            if let d = str("description") { return "Delegating: \(d.clipped(50))" }
            return "Spinning up a helper"
        case "wait_agent":
            return "Waiting on helpers"
        case "todowrite", "update_plan", "mcp__ccd_turn__update_plan":
            return "Updating the plan"
        default:
            if name.hasPrefix("mcp__") {
                let tool = name.components(separatedBy: "__").last ?? name
                return "Using \(tool.replacingOccurrences(of: "_", with: " "))"
            }
            return "Using \(name)"
        }
    }
}
