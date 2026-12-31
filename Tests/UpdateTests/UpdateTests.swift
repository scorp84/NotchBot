import XCTest
import ResourceCore
@testable import NotchBot

final class UpdateTests: XCTestCase {
    func testOnlyNewerStableReleases() {
        func eligible(_ tag: String, draft: Bool = false, preview: Bool = false) -> Bool {
            GitHubRelease(tag_name: tag, draft: draft, prerelease: preview, assets: []).newer(than: "1.1.9")
        }
        XCTAssertTrue(eligible("v1.1.10"))
        XCTAssertTrue(eligible("v2.0.0"))
        XCTAssertFalse(eligible("v2.0.0", draft: true))
        XCTAssertFalse(eligible("v2.0.0", preview: true))
        for tag in ["v1.1.9", "v1.0.12", "1.2.0", "v1.2.0-beta", "v1.2", "v1..3", "v1.2.0/a", "v1.2.00"] {
            XCTAssertFalse(eligible(tag), tag)
        }
    }

    @MainActor func testSwapAndRollbackOnlyWhenIdle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let q = ResourceQueue(directory: root)
        try q.setPaused(true)
        XCTAssertFalse(try q.performIfIdle { XCTFail() })
        try q.setPaused(false)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let job = ResourceJob(title: "Render", agent: "Test", project: "Test", kind: .render, owner: owner)
        try q.submit(job)
        XCTAssertFalse(try q.performIfIdle { XCTFail() })
        var m = ResourceMetrics(cpuLoad: 0.1, memoryPressure: "normal", thermal: "nominal", memoryBytes: 64 << 30)
        m.reclaimableBytes = 32 << 30
        XCTAssertNil(try q.claim(job.id, owner: owner, metrics: m))
        XCTAssertFalse(try q.performIfIdle { XCTFail() })
        try q.finish(job.id, owner: owner, code: 0, cancelled: false)
        let a = root.appendingPathComponent("old.app"), b = root.appendingPathComponent("new.app")
        try "old".write(to: a, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try AppUpdater.swap(a, b))
        try "new".write(to: b, atomically: true, encoding: .utf8)
        XCTAssertTrue(try q.performIfIdle { try AppUpdater.swap(a, b) })
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "new")
        try AppUpdater.swap(a, b)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "old")
    }
}

extension UpdateTests {
    func testGitHubDownloadAndValidation() async throws {
        guard ProcessInfo.processInfo.environment["NOTCHBOT_TEST_GITHUB"] == "1" else {
            throw XCTSkip("Set NOTCHBOT_TEST_GITHUB=1 to verify the current public release.")
        }
        let release = try await GitHubRelease.latest()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = try await release.stage(in: root, current: "1.0.2")
        print("Verified GitHub download", release.tag_name)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: app.appendingPathComponent("Contents/MacOS/NotchBot").path))
    }
}
