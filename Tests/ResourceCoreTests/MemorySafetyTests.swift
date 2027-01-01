import XCTest
@testable import ResourceCore

final class MemorySafetyTests: XCTestCase {
    private func sample(_ pressure: String = "normal", _ time: Double = 0, gib: Int = 32) -> ResourceMetrics {
        var m = ResourceMetrics(cpuLoad: 0.1, memoryPressure: pressure, thermal: "nominal",
                                memoryBytes: 64 << 30, measuredAt: Date(timeIntervalSince1970: time))
        m.reclaimableBytes = UInt64(gib) << 30
        return m
    }

    func testDevicePeaksCanRaiseButNeverLowerBudgets() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        for kind in [JobClass.simulator, .emulator] {
            for mode in [JobMode.managedCommand, .reservation] {
                var job = ResourceJob(title: "UI", agent: "A", project: "P", kind: kind, owner: owner, mode: mode)
                job.workload = "xcodebuild"
                var state = QueueState()
                state.jobs = (0..<3).map { _ in
                    var past = job
                    past.id = UUID()
                    past.state = .completed
                    past.peakBytes = 250 << 20
                    past.peakSource = .observed
                    return past
                } + [job]
                XCTAssertEqual(state.budget(for: job).gib, kind.estimatedRAMGiB)
                let floor = 8 + kind.estimatedRAMGiB / 2
                XCTAssertNotNil(state.blockReason(for: job.id, metrics: sample(gib: floor - 1)))
                XCTAssertNil(state.blockReason(for: job.id, metrics: sample(gib: floor)))
                state.jobs[0].peakBytes = 20 << 30
                XCTAssertEqual(state.budget(for: job).gib, 25)
            }
        }
    }

    func testRecoverySurvivesClientChangeAndRestartsOnRelapse() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let queue = ResourceQueue(directory: dir)
        let job = ResourceJob(title: "Test", agent: "A", project: "P", kind: .build, owner: owner, mode: .reservation)
        try queue.submit(job)
        func grant(_ level: String, _ time: Double) throws -> Bool {
            try ResourceQueue(directory: dir).pollReservation(job.id, owner: owner, metrics: sample(level, time)).granted
        }
        XCTAssertFalse(try grant("warning", 1))
        XCTAssertFalse(try grant("normal", 2))
        XCTAssertFalse(try grant("normal", 91))
        XCTAssertFalse(try grant("critical", 92))
        XCTAssertFalse(try grant("normal", 95))
        XCTAssertFalse(try grant("unknown", 98))
        XCTAssertFalse(try grant("normal", 100))
        XCTAssertFalse(try grant("normal", 189))
        XCTAssertTrue(try grant("normal", 190))
        XCTAssertTrue(try grant("warning", 191))
    }

    func testCleanupSerializesGrantsAndReleasesAfterError() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let queue = ResourceQueue(directory: dir)
        let job = ResourceJob(title: "test", agent: "A", project: "P", kind: .simulator, owner: owner)
        try queue.submit(job)
        XCTAssertThrowsError(try queue.withDeviceCleanup(kind: .simulator) { XCTFail() })
        XCTAssertThrowsError(try queue.withDeviceCleanup(kind: .emulator) {
            XCTAssertEqual(try queue.claim(job.id, owner: owner, metrics: sample()), "Finishing device shutdown")
            throw QueueError.invalidState
        })
        XCTAssertNil(try queue.claim(job.id, owner: owner, metrics: sample()))
        XCTAssertThrowsError(try queue.withDeviceCleanup(kind: .emulator) { XCTFail() })
    }
}

extension MemorySafetyTests {
    func testCPUTicksUseAllCoresAndHandleWrap() {
        let start: [UInt32] = [.max, 0, 0, 0, 0, 0, 0, 0]
        XCTAssertEqual(ResourceMetrics.cpuFraction(start, [0, 1, 8, 0, 1, 0, 8, 1]), 0.2)
        XCTAssertNil(ResourceMetrics.cpuFraction(start, start))
        XCTAssertNil(ResourceMetrics.cpuFraction(start, [1, 2]))
    }

    func testLongDeviceJobAllowsFirstSafeBuildBehindThreeRenders() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var queue = QueueState()
        var m = sample("normal", 1200, gib: 19)
        m.cpuLoad = 0.22
        m.gpuLoad = 0.28
        for kind in [JobClass.simulator, .render, .render, .render, .build, .build] {
            var job = ResourceJob(title: "Job", agent: "A", project: "P", kind: kind, owner: owner)
            job.submittedAt = Date(timeIntervalSince1970: 100)
            queue.jobs.append(job)
        }
        queue.jobs[0].startedAt = Date(timeIntervalSince1970: 500)
        queue.jobs[0].state = .running
        let build = queue.jobs[4].id
        XCTAssertNil(queue.blockReason(for: build, metrics: m))
        XCTAssertNotNil(queue.blockReason(for: queue.jobs[5].id, metrics: m))
        XCTAssertEqual(queue.blockReason(for: queue.jobs[1].id, metrics: m), QueueState.peakBusyReason)
        m.thermal = "fair"
        XCTAssertNotNil(queue.blockReason(for: build, metrics: m))
        m.reclaimableBytes = 20 << 30
        XCTAssertNil(queue.blockReason(for: build, metrics: m))
        m.cpuLoad = 0.31
        XCTAssertNotNil(queue.blockReason(for: build, metrics: m))
        m.cpuLoad = 0.22
        m.thermal = "serious"
        XCTAssertNotNil(queue.blockReason(for: build, metrics: m))
        m.thermal = "nominal"
        m.reclaimableBytes = 17 << 30
        XCTAssertNotNil(queue.blockReason(for: build, metrics: m))
        m.reclaimableBytes = 19 << 30
        queue.jobs[2].priorityChange = PriorityChange(fromPosition: 3, toPosition: 2, changedAt: Date())
        XCTAssertNotNil(queue.blockReason(for: build, metrics: m))
    }
}
