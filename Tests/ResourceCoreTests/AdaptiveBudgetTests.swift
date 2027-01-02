import XCTest
@testable import ResourceCore

final class AdaptiveBudgetTests: XCTestCase {
    func testLearningAndDiskAdmission() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: "Compiler", agent: "CLI", project: "Demo", kind: .build, owner: owner)
        job.workload = "swift"
        var queue = QueueState()
        queue.jobs = [job]
        var metrics = ResourceMetrics(cpuLoad: 0.1, memoryPressure: "normal", thermal: "nominal", memoryBytes: 64 << 30)
        metrics.reclaimableBytes = 13 << 30
        metrics.diskFreeBytes = 24_999_999_999
        XCTAssertNotNil(queue.blockReason(for: job.id, metrics: metrics))
        metrics.diskFreeBytes = 25_000_000_000
        XCTAssertNil(queue.blockReason(for: job.id, metrics: metrics))
        var previous = job
        previous.state = .completed
        for (peak, expected) in [(4, 8), (12, 8), (8, 15)] {
            XCTAssertEqual(queue.budget(for: job).gib, expected)
            previous.id = UUID()
            previous.peakBytes = UInt64(peak) << 30
            queue.jobs.append(previous)
        }
        XCTAssertEqual(queue.budget(for: job).gib, 15)
        XCTAssertNotNil(queue.blockReason(for: job.id, metrics: metrics))
        previous.state = .failed
        previous.peakBytes = 50 << 30
        queue.jobs.append(previous)
        XCTAssertEqual(queue.budget(for: job).gib, 15)
        job.workload = "gradle"
        XCTAssertEqual(queue.budget(for: job).runs, 0)
        job.workload = "swift"
        job.mode = .reservation
        XCTAssertEqual(queue.budget(for: job).gib, 15)
        XCTAssertNotNil(queue.blockReason(for: job.id, metrics: metrics))
        job.workload = nil
        XCTAssertEqual(queue.budget(for: job).runs, 0)
    }
}
