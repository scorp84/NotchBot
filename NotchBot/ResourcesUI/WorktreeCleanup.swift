import Foundation
import ResourceCore

struct Worktree: Identifiable, Equatable {
    enum Status: String, CaseIterable { case ready = "Eligible", review = "Review", protected = "Protected" }
    let repo: URL
    let folder: URL
    let head: String
    let branch: String
    var id: String { folder.path }
    var lockedOrMissing = false
    var status = Status.protected
    var reason = "Could not verify worktree"
    var fingerprint: Int?
    var bytes: Int64?
    var changed: Date?
    var checks: [String] = []
    var mergeTarget: String?
    var ignoredPaths: [String]?
    var ignoredEntries: Int? { ignoredPaths?.count }

    var explanation: String {
        guard status == .ready, let mergeTarget else { return reason }
        return "Clean · HEAD included in " + mergeTarget
    }
}

struct CleanupError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum CleanupCommand {
    @discardableResult
    static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval = 60) throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "GIT_OPTIONAL_LOCKS": "0",
                         "GIT_TERMINAL_PROMPT": "0", "GIT_NO_LAZY_FETCH": "1", "LC_ALL": "C"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let stop = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: stop)
        defer { stop.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let result = String(data: data, encoding: .utf8) else {
            throw CleanupError("\(p.executableURL!.lastPathComponent) check failed or timed out")
        }
        return result
    }
}

/// Only Git-registered linked worktrees can enter this flow. Scans never invoke removal.
struct WorktreeCleanup {
    var backupRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".notchbot/backups")
    var minimumAge: TimeInterval = 6 * 3600
    private let fm = FileManager.default

    private func git(_ path: URL, _ args: String...) throws -> String {
        try CleanupCommand.run("/usr/bin/git", ["-C", path.path, "-c", "core.fsmonitor=false", "-c", "core.hooksPath=/dev/null"] + args)
    }

    func list(_ repo: URL) throws -> [Worktree] {
        let records = try git(repo, "worktree", "list", "--porcelain", "-z").components(separatedBy: "\0\0")
        guard let first = records.first?.components(separatedBy: "\0").first,
              first.hasPrefix("worktree ") else { throw CleanupError("Missing primary checkout") }
        let root = URL(fileURLWithPath: String(first.dropFirst(9)), isDirectory: true)
        return records.dropFirst().compactMap { record in
            let fields = record.components(separatedBy: "\0")
            func value(_ key: String) -> String? {
                fields.first { $0.hasPrefix(key) }.map { String($0.dropFirst(key.count)) }
            }
            guard let path = value("worktree "), path.hasPrefix("/"), let head = value("HEAD ") else { return nil }
            var item = Worktree(repo: root, folder: URL(fileURLWithPath: path, isDirectory: true),
                                head: head, branch: value("branch refs/heads/") ?? "")
            if fields.contains(where: { $0.hasPrefix("locked") || $0.hasPrefix("prunable") }) {
                item.lockedOrMissing = true
                item.reason = "Locked or missing"
            }
            return item
        }
    }

    func inspect(_ original: Worktree, active: [String], linkedPaths: Set<String> = []) -> Worktree {
        var item = original
        item.checks = []
        item.mergeTarget = nil
        item.ignoredPaths = nil
        let folder = item.folder
        func protect(_ reason: String, review: Bool = false) -> Worktree {
            item.status = review ? .review : .protected
            item.reason = reason
            return item
        }
        do {
            guard !item.lockedOrMissing else { return item }
            guard let canonical = realpath(item.id, nil) else { return protect("Missing folder") }
            defer { free(canonical) }
            guard String(cString: canonical) == item.id,
                  try git(folder, "rev-parse", "--show-toplevel") == folder.path + "\n",
                  try git(folder, "rev-parse", "HEAD") == item.head + "\n",
                  try git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir") ==
                    git(item.repo, "rev-parse", "--path-format=absolute", "--git-common-dir")
            else { return protect("Missing or changed checkout") }
            let admin = URL(fileURLWithPath: String(try git(folder, "rev-parse", "--absolute-git-dir").dropLast()))
            for state in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_START", "rebase-apply", "rebase-merge", "sequencer", "index.lock"] {
                if fm.fileExists(atPath: admin.appendingPathComponent(state).path) { return protect("Git operation in progress") }
            }
            item.checks.append("Git confirmed this linked checkout and HEAD. No lock or Git operation detected.")
            let inventory = try inventory(folder, linkedPaths: linkedPaths)
            item.bytes = inventory.bytes
            item.fingerprint = inventory.fingerprint
            item.changed = try [folder, admin.appendingPathComponent("HEAD"), admin.appendingPathComponent("index"),
                                admin.appendingPathComponent("logs/HEAD")].filter { fm.fileExists(atPath: $0.path) }
                .compactMap { try $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max()
            item.changed = max(item.changed ?? .distantPast, inventory.newest)
            if inventory.nested { return protect("Nested repository") }
            let aliases = [item.id, folder.resolvingSymlinksInPath().path]
            if active.contains(where: { path in aliases.contains { path == $0 || path.hasPrefix($0 + "/") } }) { return protect("In use") }
            item.checks.append("No matching active session or process working directory found at scan time.")
            guard !item.branch.isEmpty else { return protect("Detached HEAD", review: true) }
            guard !["main", "master", "develop"].contains(item.branch), !item.branch.hasPrefix("release/") else {
                return protect("Long-lived branch")
            }
            guard try git(folder, "symbolic-ref", "HEAD") == "refs/heads/" + item.branch + "\n",
                  try git(folder, "status", "--porcelain=v1", "-z", "--untracked-files=normal", "--ignore-submodules=none").isEmpty
            else { return protect("Local changes or untracked files", review: true) }
            item.checks.append("No staged changes, modified tracked files or untracked files outside Git’s ignore rules.")
            let files = try git(folder, "ls-files", "-v", "--stage", "-z")
            guard files.split(separator: "\0").allSatisfy({ $0.hasPrefix("H ") && !$0.hasPrefix("H 160000 ") }) else {
                return protect("Submodule or hidden index entries")
            }
            item.checks.append("No submodules, nested repositories or hidden index entries detected.")
            item.ignoredPaths = try git(folder, "ls-files", "--others", "--ignored", "--exclude-standard", "--directory", "-z")
                .split(separator: "\0").map(String.init)
            let base = (try? git(item.repo, "symbolic-ref", "refs/remotes/origin/HEAD")).map { String($0.dropLast()) }
            let target = base ?? "refs/heads/main"
            let reference = target.replacingOccurrences(of: "refs/remotes/", with: "").replacingOccurrences(of: "refs/heads/", with: "")
            guard let ref = try? git(item.repo, "rev-parse", "--verify", target + "^{commit}") else {
                return protect("Missing local reference " + reference, review: true)
            }
            let tip = String(ref.dropLast())
            guard target != "refs/heads/" + item.branch, target != "refs/remotes/origin/" + item.branch,
                  (try? git(item.repo, "merge-base", "--is-ancestor", item.head, tip)) != nil else {
                return protect("Cannot verify inclusion in " + reference, review: true)
            }
            item.mergeTarget = reference
            item.checks.append("HEAD \(item.head.prefix(10)) is included in \(reference) at \(tip.prefix(10)). Git used the local ref without fetching.")
            guard let date = item.changed, Date().timeIntervalSince(date) >= minimumAge else { return protect("Recent checkout activity") }
            item.checks.append("No file or Git metadata changes detected for at least \(Int(minimumAge / 3600)) hours.")
            item.status = .ready
            item.reason = "Merged · clean"
            return item
        } catch { return protect(error.localizedDescription) }
    }

    // Include ignored files in the preview token. A root folder timestamp alone misses
    // writes to an existing file below it. Never traverse links or discard a nested repo.
    private func inventory(_ root: URL, linkedPaths: Set<String>) throws -> (bytes: Int64, newest: Date, fingerprint: Int, nested: Bool) {
        var failure: Error?
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [], errorHandler: { _, error in
            failure = error
            return false
        }) else { throw CleanupError("Cannot read checkout") }
        var nested = false
        var bytes: Int64 = 0
        var newest = Date.distantPast
        var fingerprint = 0
        var top = stat()
        guard lstat(root.path, &top) == 0 else { throw CleanupError("Cannot inspect checkout") }
        for case let file as URL in walker {
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_dev == top.st_dev else {
                throw CleanupError("Inaccessible file or mounted volume")
            }
            let kind = info.st_mode & S_IFMT
            if file.lastPathComponent == ".git" && (walker.level != 1 || kind != S_IFREG) {
                nested = true
            }
            // A linked checkout inside another checkout has its own row and size.
            if kind == S_IFDIR && linkedPaths.contains(file.path) {
                nested = true
                walker.skipDescendants()
                continue
            }
            guard kind == S_IFREG || kind == S_IFDIR || kind == S_IFLNK else {
                throw CleanupError("Special file in checkout")
            }
            bytes += info.st_blocks * 512
            newest = max(newest, Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
            var hash = Hasher()
            hash.combine(file.path)
            hash.combine(info.st_ino)
            hash.combine(info.st_size)
            hash.combine(info.st_ctimespec.tv_sec)
            hash.combine(info.st_ctimespec.tv_nsec)
            fingerprint ^= hash.finalize()
        }
        if let failure { throw failure }
        return (bytes, newest, fingerprint, nested)
    }

    func busyPaths(openFiles: Bool = false) throws -> [String] {
        let options = ["-nP", "-a", "-u", String(getuid()), "-F0n"] + (openFiles ? [] : ["-d", "cwd"])
        return try CleanupCommand.run("/usr/sbin/lsof", options).split(separator: "\0")
            .filter { $0.hasPrefix("n/") }.map { String($0.dropFirst()) }
    }

    func removeConfirmed(_ preview: Worktree, backup: Bool, stage: (String) -> Void = { _ in }, active: () throws -> [String]) throws -> URL? {
        func validate() throws {
            guard preview.status == .ready, let current = try list(preview.repo).first(where: { $0.id == preview.id }),
                  inspect(current, active: try active() + busyPaths(openFiles: true)) == preview else {
                throw CleanupError("Changed or in use. Scan again.")
            }
        }
        stage("Checking Git, sessions and open files")
        try validate()
        let destination = backup ? try makeBackup(preview, stage: stage) : nil
        if backup {
            stage("Rechecking the worktree")
            try validate()
        }
        stage("Removing the worktree")
        _ = try git(preview.repo, "worktree", "remove", "--", preview.id)
        return destination
    }

    private func makeBackup(_ preview: Worktree, stage: (String) -> Void) throws -> URL {
        stage("Creating ZIP backup")
        let destination = backupRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard !destination.resolvingSymlinksInPath().path.hasPrefix(preview.id + "/") else {
            throw CleanupError("Backup location inside checkout")
        }
        try fm.createDirectory(at: destination, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let archive = destination.appendingPathComponent("checkout.zip")
        let manifest = ["path": preview.id, "repo": preview.repo.path, "head": preview.head, "branch": preview.branch]
        try JSONEncoder().encode(manifest).write(to: destination.appendingPathComponent("manifest.json"))
        try CleanupCommand.run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", preview.id, archive.path], timeout: 1800)
        stage("Verifying ZIP backup")
        try CleanupCommand.run("/usr/bin/unzip", ["-tqq", archive.path], timeout: 1800)
        return destination
    }
}
