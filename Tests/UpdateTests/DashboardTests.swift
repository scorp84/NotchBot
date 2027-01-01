import XCTest
import ResourceCore
@testable import NotchBot

final class DashboardTests: XCTestCase {
    @MainActor
    func testSharedQueueMovePauseUndoAndExternalChange() async throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let queue = ResourceQueue(directory: path)
        let store = ResourceStore(queue: queue)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let jobs = ["Release tests", "Render", "Export"].map {
            ResourceJob(title: $0, agent: "Codex", project: "Testing", kind: .render, owner: owner)
        }
        try jobs.forEach { _ = try queue.submit($0) }
        let order = jobs.map(\.id)
        await store.refresh()
        store.move(order[2], by: -1)
        try await waitForAction(store)
        XCTAssertEqual(store.snapshot?.queue.waiting.map(\.id), [order[0], order[2], order[1]])
        XCTAssertTrue(store.canUndoMove)
        store.perform { try $0.setPaused(true) }
        try await waitForAction(store)
        XCTAssertTrue(store.snapshot?.queue.paused == true)
        store.undoMove()
        try await waitForAction(store)
        XCTAssertEqual(store.snapshot?.queue.waiting.map(\.id), order)
        XCTAssertFalse(store.canUndoMove)
        store.move(order[2], to: 0)
        try await waitForAction(store)
        try queue.move(order[1], to: 0)
        store.undoMove()
        try await waitForAction(store)
        XCTAssertNotNil(store.actionError)
        XCTAssertFalse(store.canUndoMove)
        XCTAssertEqual(store.snapshot?.queue.waiting.map(\.id), [order[1], order[2], order[0]])
        XCTAssertTrue(store.snapshot?.queue.paused == true)
    }

    @MainActor
    private func waitForAction(_ store: ResourceStore) async throws {
        for _ in 0..<500 where store.updating { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(store.updating)
    }

    func testStaleConfirmationCannotCancelRunningCommand() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let queue = ResourceQueue(directory: path)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let job = ResourceJob(title: "Build", agent: "Codex", project: "Test", kind: .build, owner: owner)
        try queue.submit(job)
        var calm = ResourceMetrics(cpuLoad: 0.1, memoryPressure: "normal", thermal: "nominal", memoryBytes: 64 << 30)
        calm.reclaimableBytes = 32 << 30
        XCTAssertNil(try queue.claim(job.id, owner: owner, metrics: calm))
        XCTAssertThrowsError(try queue.cancel(job.id, expectedState: .waiting))
        XCTAssertFalse(try queue.job(job.id).cancelRequested)
        try queue.cancel(job.id, expectedState: .running)
        XCTAssertTrue(try queue.job(job.id).cancelRequested)
    }

    @MainActor
    func testDashboardRouteResetsSearchAndFocus() {
        let route = DashboardNavigation()
        route.searching = true
        route.query = "Blender"
        let job = UUID()
        route.select(.queue, job: job)
        XCTAssertEqual(route.focusedJob, job)
        XCTAssertEqual(route.query, "")
        XCTAssertFalse(route.searching)
        route.select(.usage)
        XCTAssertNil(route.focusedJob)
        XCTAssertEqual(route.tab, .usage)
        XCTAssertEqual(NotchTab.agents.width, 494)
        XCTAssertEqual(NotchTab.resources.width, 600)
    }
}
