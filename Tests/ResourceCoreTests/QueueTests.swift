import XCTest
@testable import ResourceCore

final class QueueTests: XCTestCase {
    var calm: ResourceMetrics {
        var snapshot = ResourceMetrics(cpuLoad: 0.1, memoryPressure: "normal", thermal: "nominal", memoryBytes: 64 * 1_073_741_824)
        snapshot.reclaimableBytes = 32 * 1_073_741_824
        return snapshot
    }
    func testExclusiveAndReorder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let a = ResourceJob(title: "render", agent: "Claude", project: "A", kind: .render, owner: owner)
        let b = ResourceJob(title: "sim", agent: "Codex", project: "B", kind: .simulator, owner: owner)
        try queue.submit(a); try queue.submit(b)
        XCTAssertNotNil(try queue.claim(b.id, owner: owner, metrics: calm))
        try queue.move(b.id, to: 0)
        XCTAssertNil(try queue.claim(b.id, owner: owner, metrics: calm))
        XCTAssertNotNil(try queue.claim(a.id, owner: owner, metrics: calm))
        try queue.finish(b.id, owner: owner, code: 0, cancelled: false)
        XCTAssertNil(try queue.claim(a.id, owner: owner, metrics: calm))
        try queue.finish(a.id, owner: owner, code: 4, cancelled: false)
        XCTAssertEqual(try queue.job(a.id).state, .failed)
    }

    func testPressurePauseAndCancellation() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let job = ResourceJob(title: "test", agent: "Codex", project: "A", kind: .build, owner: owner)
        try queue.submit(job)
        try queue.setPaused(true)
        XCTAssertEqual(try queue.claim(job.id, owner: owner, metrics: calm), "Queue paused")
        try queue.setPaused(false)
        var pressure = calm; pressure.memoryPressure = "critical"
        XCTAssertNotNil(try queue.claim(job.id, owner: owner, metrics: pressure))
        try queue.cancel(job.id)
        XCTAssertEqual(try queue.job(job.id).state, .cancelled)
        XCTAssertThrowsError(try queue.claim(job.id, owner: owner, metrics: calm))
    }

    func testConcurrentClaimsNeverOverbook() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let jobs = (0..<8).map { ResourceJob(title: "Build \($0)", agent: "Agent", project: "P", kind: .build, owner: owner) }
        for job in jobs { try queue.submit(job) }
        DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
            _ = try? ResourceQueue(directory: dir).claim(jobs[i].id, owner: owner, metrics: calm)
        }
        let state = try queue.snapshot().queue
        XCTAssertLessThanOrEqual(state.running.count, 2)
        XCTAssertGreaterThanOrEqual(state.running.count, 1)
        XCTAssertEqual(state.waiting.count + state.running.count, jobs.count)
    }

    func testGPUAndThermalPressureAndUnmanagedWorkloads() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let job = ResourceJob(title: "Render", agent: "A", project: "P", kind: .render, owner: owner)
        var state = QueueState()
        state.jobs = [job]
        var gpu = calm; gpu.gpuLoad = 0.9
        XCTAssertEqual(state.blockReason(for: job.id, metrics: gpu), "GPU load is high")
        gpu.gpuLoad = nil
        XCTAssertNil(state.blockReason(for: job.id, metrics: gpu))
        gpu.observedHeavy = [.init(name: "Blender", group: 4321)]
        XCTAssertEqual(state.blockReason(for: job.id, metrics: gpu), "Unmanaged workload: Blender")
        var hot = calm; hot.thermal = "serious"
        XCTAssertEqual(state.blockReason(for: job.id, metrics: hot), "Mac needs to cool down")
        var cpu = calm; cpu.cpuLoad = 0.9
        XCTAssertEqual(state.blockReason(for: job.id, metrics: cpu), "CPU load is high")
    }

    func testNativeReservationSharesQueueAndReleases() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let reservation = ResourceJob(title: "Native iOS test", agent: "Codex", project: "P", kind: .simulator, owner: owner, mode: .reservation)
        let cmd = ResourceJob(title: "Render", agent: "Claude", project: "P", kind: .render, owner: owner)
        try queue.submit(reservation); try queue.submit(cmd)
        let granted = try queue.pollReservation(reservation.id, owner: owner, metrics: calm)
        XCTAssertTrue(granted.granted)
        XCTAssertNotNil(try queue.claim(cmd.id, owner: owner, metrics: calm))
        try queue.cancel(reservation.id)
        let stopped = try queue.pollReservation(reservation.id, owner: owner, metrics: calm)
        XCTAssertFalse(stopped.granted)
        XCTAssertEqual(stopped.job.state, .running)
        XCTAssertNotNil(try queue.claim(cmd.id, owner: owner, metrics: calm))
        try queue.releaseReservation(reservation.id, owner: owner, success: true)
        XCTAssertEqual(try queue.job(reservation.id).state, .cancelled)
        XCTAssertNil(try queue.claim(cmd.id, owner: owner, metrics: calm))
    }
}

extension QueueTests {
    private func pair(_ running: JobClass, _ waiting: JobClass, age: Double = 10) throws -> QueueState {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var first = ResourceJob(title: "first", agent: "A", project: "P", kind: running, owner: owner)
        first.state = .running
        first.startedAt = Date().addingTimeInterval(-age)
        let second = ResourceJob(title: "second", agent: "B", project: "Q", kind: waiting, owner: owner)
        var state = QueueState()
        state.jobs = [first, second]
        return state
    }

    func testMemoryAlwaysWins() throws {
        for kind in JobClass.allCases {
            var state = try pair(.build, kind)
            state.jobs.removeFirst()
            let id = state.jobs[0].id
            for level in ["warning", "critical", "unknown"] {
                var m = calm
                m.memoryPressure = level
                XCTAssertEqual(state.blockReason(for: id, metrics: m), "Memory pressure: \(level)")
            }
            var m = calm
            m.reclaimableBytes = nil
            XCTAssertNotNil(state.blockReason(for: id, metrics: m))
            m.reclaimableBytes = 2 * 1_073_741_824
            XCTAssertNotNil(state.blockReason(for: id, metrics: m))
            XCTAssertNil(state.blockReason(for: id, metrics: calm))
        }
    }

    func testParallelismWithHeadroomOnly() throws {
        var m = calm
        m.gpuLoad = 0.1
        for a in JobClass.allCases {
            for b in JobClass.allCases {
                let state = try pair(a, b)
                let id = state.jobs[1].id
                let fits = (a == .build || b == .build) && a != .heavy && b != .heavy
                XCTAssertEqual(state.blockReason(for: id, metrics: m) == nil, fits, "\(a) + \(b)")
                let starting = try pair(a, b, age: 0)
                XCTAssertNotNil(starting.blockReason(for: starting.jobs[1].id, metrics: m))
            }
        }
        let mixed = try pair(.render, .build)
        let id = mixed.jobs[1].id
        for load in [nil, 0.51] as [Double?] {
            var busy = m
            busy.gpuLoad = load
            XCTAssertNotNil(mixed.blockReason(for: id, metrics: busy))
        }
        var busy = m
        busy.cpuLoad = 0.41
        XCTAssertNotNil(mixed.blockReason(for: id, metrics: busy))
        busy = m
        busy.reclaimableBytes = 19 * 1_073_741_824
        XCTAssertNotNil(mixed.blockReason(for: id, metrics: busy))
        busy = m
        busy.thermal = "fair"
        XCTAssertNotNil(mixed.blockReason(for: id, metrics: busy))
        let builds = try pair(.build, .build)
        busy = m
        busy.cpuLoad = 0.66
        XCTAssertNotNil(builds.blockReason(for: builds.jobs[1].id, metrics: busy))
    }

    func testReadyHeadWinsAndBackfillIsBounded() throws {
        var state = try pair(.render, .simulator)
        let build = try pair(.build, .build).jobs[1]
        state.jobs.append(build)
        var m = calm
        m.gpuLoad = 0.1
        XCTAssertNil(state.blockReason(for: build.id, metrics: m))
        state.jobs[1].submittedAt = Date().addingTimeInterval(-600)
        XCTAssertNil(state.blockReason(for: build.id, metrics: m))
        state.jobs.removeFirst()
        m.gpuLoad = 0.95
        XCTAssertNotNil(state.blockReason(for: build.id, metrics: m))
        m.gpuLoad = 0.1
        state.jobs[0].submittedAt = Date()
        XCTAssertNotNil(state.blockReason(for: build.id, metrics: m))
        m.gpuLoad = 0.95
        XCTAssertNil(state.blockReason(for: build.id, metrics: m))
        state.paused = true
        XCTAssertNotNil(state.blockReason(for: build.id, metrics: m))
    }
}

extension QueueTests {
    func testPrioritizeReleaseTestBeforeRenderAndNotifyBoth() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let render = ResourceJob(title: "Reel", agent: "Grok Build", project: "A", kind: .render, owner: owner)
        let test = ResourceJob(title: "Release", agent: "Codex", project: "B", kind: .emulator, owner: owner, mode: .reservation)
        let build = ResourceJob(title: "Build", agent: "Claude", project: "C", kind: .build, owner: owner)
        try queue.setPaused(true)
        XCTAssertEqual(try queue.submit(render), 1)
        XCTAssertEqual(try queue.submit(test), 2)
        XCTAssertEqual(try queue.submit(build), 3)
        try queue.move(test.id, to: 0)
        let waiting = try queue.pollReservation(test.id, owner: owner, metrics: calm)
        XCTAssertEqual(waiting.queuePosition, 1)
        XCTAssertFalse(waiting.granted)
        XCTAssertEqual(waiting.priorityNotice, "Manual priority change: #2 → #1")
        let delayed = try queue.claimCommand(render.id, owner: owner, metrics: calm)
        XCTAssertEqual(delayed.queuePosition, 2)
        XCTAssertEqual(delayed.priorityNotice, "Manual priority change: #1 → #2")
        XCTAssertNil(try queue.job(build.id).priorityChange)
        try queue.setPaused(false)
        var busy = calm
        busy.gpuLoad = 0.99
        XCTAssertNotNil(try queue.claim(build.id, owner: owner, metrics: busy))
        busy.memoryPressure = "warning"
        XCTAssertFalse(try queue.pollReservation(test.id, owner: owner, metrics: busy).granted)
        var recovered = calm
        XCTAssertFalse(try queue.pollReservation(test.id, owner: owner, metrics: recovered).granted)
        recovered.measuredAt.addTimeInterval(90)
        let granted = try queue.pollReservation(test.id, owner: owner, metrics: recovered)
        XCTAssertTrue(granted.granted)
        XCTAssertNil(granted.queuePosition)
        XCTAssertEqual(granted.priorityNotice, waiting.priorityNotice)
        XCTAssertThrowsError(try queue.move(test.id, to: 1))
        XCTAssertNotNil(try queue.claim(render.id, owner: owner, metrics: recovered))
        try queue.releaseReservation(test.id, owner: owner, success: true)
        XCTAssertNil(try queue.claim(render.id, owner: owner, metrics: recovered))
    }
}
