import XCTest
import ResourceCore
@testable import NotchBot

final class CleanupTests: XCTestCase {
    private func git(_ dir: URL, _ args: String...) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir.path, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                       "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null"] + args
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
    }

    func testManualOnlyAndBackup() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let repo = root.appendingPathComponent("main repo")
        let linked = root.appendingPathComponent("second checkout")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        try git(repo, "init", "-b", "main")
        try Data(".env\n".utf8).write(to: repo.appendingPathComponent(".gitignore"))
        try git(repo, "add", ".gitignore")
        try git(repo, "commit", "-m", "initial")
        try git(repo, "worktree", "add", "-b", "finished", linked.path)
        let service = WorktreeCleanup(backupRoot: root.appendingPathComponent("backups"), minimumAge: 0)
        let original = try XCTUnwrap(service.list(repo).first)
        XCTAssertEqual(try service.list(linked).count, 1)
        XCTAssertEqual(service.inspect(original, active: [linked.path + "/sub"]).status, .protected)
        XCTAssertEqual(WorktreeCleanup().inspect(original, active: []).status, .protected)
        let note = linked.appendingPathComponent("note")
        let preview = service.inspect(original, active: [])
        XCTAssertEqual(preview.status, .ready, preview.reason)
        XCTAssertEqual(preview.mergeTarget, "main")
        XCTAssertTrue(preview.checks.contains { $0.contains(String(original.head.prefix(10))) && $0.contains("main") })
        XCTAssertTrue(preview.explanation.contains("main"))
        XCTAssertEqual(preview.ignoredEntries, 0)
        try Data("keep".utf8).write(to: note)
        XCTAssertEqual(service.inspect(original, active: []).status, .review)
        XCTAssertThrowsError(try service.removeConfirmed(preview, backup: false) { [] })
        XCTAssertTrue(fm.fileExists(atPath: note.path))
        try fm.removeItem(at: note)
        try git(repo, "worktree", "lock", linked.path)
        XCTAssertEqual(service.inspect(try XCTUnwrap(service.list(repo).first), active: []).status, .protected)
        try git(repo, "worktree", "unlock", linked.path)
        try Data("secret".utf8).write(to: linked.appendingPathComponent(".env"))
        let beforeWrite = service.inspect(original, active: [])
        XCTAssertEqual(beforeWrite.ignoredEntries, 1)
        try Data("edited".utf8).write(to: linked.appendingPathComponent(".env"))
        XCTAssertThrowsError(try service.removeConfirmed(beforeWrite, backup: false) { [] })
        let nested = linked.appendingPathComponent("nested")
        try fm.createDirectory(at: nested.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let blocked = service.inspect(original, active: [])
        XCTAssertEqual(blocked.status, .protected)
        XCTAssertEqual(blocked.reason, "Nested repository")
        XCTAssertNotNil(blocked.bytes)
        try fm.removeItem(at: nested)
        let final = service.inspect(original, active: [])
        var checks = 0
        XCTAssertThrowsError(try service.removeConfirmed(final, backup: true) {
            checks += 1
            return checks == 2 ? [linked.path] : []
        })
        XCTAssertEqual(checks, 2)
        XCTAssertTrue(fm.fileExists(atPath: linked.path))
        var phases = [String]()
        let backup = try XCTUnwrap(service.removeConfirmed(final, backup: true, stage: { phases.append($0) }) { [] })
        XCTAssertEqual(phases, ["Checking Git, sessions and open files", "Creating ZIP backup",
                                "Verifying ZIP backup", "Rechecking the worktree", "Removing the worktree"])
        XCTAssertFalse(fm.fileExists(atPath: linked.path))
        XCTAssertTrue(fm.fileExists(atPath: backup.appendingPathComponent("manifest.json").path))
        let restore = Process()
        restore.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        restore.arguments = ["-x", "-k", backup.appendingPathComponent("checkout.zip").path, root.appendingPathComponent("restore").path]
        try restore.run()
        restore.waitUntilExit()
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("restore/.env")), "edited")
        try git(repo, "show-ref", "--verify", "refs/heads/finished")
        try git(repo, "worktree", "add", linked.path, "finished")
        let unarchived = WorktreeCleanup(backupRoot: root.appendingPathComponent("unused"), minimumAge: 0)
        try Data("local".utf8).write(to: linked.appendingPathComponent(".env"))
        let noZip = unarchived.inspect(try XCTUnwrap(unarchived.list(repo).first), active: [])
        XCTAssertEqual(noZip.ignoredPaths, [".env"])
        XCTAssertThrowsError(try unarchived.removeConfirmed(noZip, backup: false) { [linked.path] })
        XCTAssertNil(try unarchived.removeConfirmed(noZip, backup: false) { [] })
        XCTAssertFalse(fm.fileExists(atPath: unarchived.backupRoot.path))
        XCTAssertFalse(fm.fileExists(atPath: linked.path))
        try git(repo, "show-ref", "--verify", "refs/heads/finished")
    }

    @MainActor
    func testProgressKeepsListStableUntilLastResult() {
        let model = CleanupModel()
        let root = URL(fileURLWithPath: "/demo")
        let items = ["one", "two", "three"].map {
            Worktree(repo: root, folder: root.appendingPathComponent($0), head: "abc", branch: $0)
        }
        model.rows = items
        model.busy = true
        model.selected = Set(items.map(\.id))
        model.removal = RemovalProgress(items: items)
        model.record(items[0], error: nil)
        model.record(items[1], error: "In use")
        XCTAssertTrue(model.busy)
        XCTAssertEqual(model.rows, items)
        XCTAssertEqual(model.removal?.current, items[2])
        XCTAssertEqual(model.removal?.completed, 2)
        XCTAssertEqual(model.removal?.finished, false)
        model.record(items[2], error: nil)
        XCTAssertFalse(model.busy)
        XCTAssertEqual(model.rows, [items[1]])
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(model.removal?.finished, true)
        XCTAssertNil(model.removal?.current)
        XCTAssertEqual(model.removal?.skipped, ["/demo/two · In use"])
        XCTAssertEqual(model.message, "2 removed · 1 skipped")
    }

    func testSelectAllOnlyIncludesVisibleEligibleRows() {
        let repo = URL(fileURLWithPath: "/test")
        let rows = [Worktree.Status.ready, .ready, .review, .protected].enumerated().map { index, status in
            Worktree(repo: repo, folder: repo.appendingPathComponent(String(index)), head: "123", branch: "sample", status: status)
        }
        XCTAssertEqual(CleanupSelection.eligible(rows, kept: [], filter: nil), [rows[0].id, rows[1].id])
        XCTAssertEqual(CleanupSelection.eligible(rows, kept: [rows[0].id], filter: .ready), [rows[1].id])
        XCTAssertTrue(CleanupSelection.eligible(rows, kept: [], filter: .review).isEmpty)
        XCTAssertTrue(CleanupSelection.eligible(rows, kept: [], filter: .protected).isEmpty)
    }

    func testStorageUsesRepositoryPathsAndKeepsUnknownSizesSeparate() {
        func row(_ repo: String, _ path: String, _ bytes: Int64?) -> Worktree {
            Worktree(repo: URL(fileURLWithPath: repo), folder: URL(fileURLWithPath: path),
                     head: "123", branch: "sample", bytes: bytes)
        }
        let storage = CleanupStorage([row("/one/Demo", "/work/a", 4_000_000_000),
                                      row("/one/Demo", "/work/b", 2_000_000_000),
                                      row("/two/Demo", "/work/c", 5_000_000_000),
                                      row("/two/Demo", "/work/d", nil)])
        XCTAssertEqual(storage.bytes, 11_000_000_000)
        XCTAssertEqual(storage.unknown, 1)
        XCTAssertEqual(storage.projects.map(\.bytes), [6_000_000_000, 5_000_000_000])
        XCTAssertEqual(storage.projects.map(\.name), ["one/Demo", "two/Demo"])
        XCTAssertEqual(CleanupStorage([]).bytes, 0)
    }

    func testSurvivorNeedsLostOwnerAndLiveProcess() throws {
        var monitor = LeftoverMonitor()
        var queue = QueueState()
        let current = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: "Build", agent: "Codex", project: "Test", kind: .build, owner: current)
        job.state = .running
        queue.jobs = [job]
        let process = ProcessUsage(pid: getpid(), parentPID: getppid(), name: "test", cpu: nil, memoryBytes: nil, gpu: nil)
        let readings = [job.id: JobUsage(cpu: nil, memoryBytes: nil, gpu: nil, processes: [process])]
        XCTAssertTrue(monitor.update(queue: queue, jobs: readings, sessions: [:]).isEmpty)
        let data = Data("{\"pid\":0,\"startSeconds\":0,\"startMicroseconds\":0}".utf8)
        queue.jobs[0].owner = try JSONDecoder().decode(ProcessIdentity.self, from: data)
        XCTAssertEqual(monitor.update(queue: queue, jobs: readings, sessions: [:]).count, 1)
        XCTAssertEqual(monitor.update(queue: QueueState(), jobs: [:], sessions: [:]).count, 1)
    }

    func testWarningsNeedSustainedLoadAndClear() throws {
        var monitor = BudgetMonitor()
        var metrics = ResourceMetrics(cpuLoad: 0.9, memoryPressure: "normal", thermal: "nominal", memoryBytes: 64 << 30)
        var queue = QueueState()
        var job = ResourceJob(title: "Build", agent: "Codex", project: "Demo", kind: .build,
                              owner: try XCTUnwrap(ProcessIdentity.identify(getpid())))
        queue.jobs.append(job)
        job.id = UUID()
        job.state = .running
        queue.jobs.append(job)
        func warnings(_ ram: UInt64) -> [String] {
            monitor.evaluate(.init(queue: queue, metrics: metrics), history: [], sessions: [], direct: [:],
                             jobs: [job.id: JobUsage(cpu: 0.6, memoryBytes: ram, gpu: nil, processes: [])])
        }
        for step in 0...12 {
            XCTAssertEqual(warnings(25 << 30).count, (step >= 6 ? 1 : 0) + (step == 12 ? 1 : 0))
            metrics.measuredAt.addTimeInterval(10)
        }
        queue.jobs.removeFirst()
        XCTAssertTrue(warnings(0).isEmpty)
        metrics.diskFreeBytes = 20_000_000_000
        XCTAssertEqual(warnings(0).count, 1)
    }
}
