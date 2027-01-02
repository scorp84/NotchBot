import XCTest
@testable import ResourceCore

final class EngineRegressionTests: XCTestCase {
    let owner = ProcessIdentity.identify(getpid())!
    let now = Date()
    func job(_ kind: JobClass = .build, project: String = "Sample") -> ResourceJob {
        var j = ResourceJob(title: "Private", agent: "Test", project: project, kind: kind, owner: owner)
        j.workload = kind == .build ? "swift" : kind == .render ? "blender" : "other"
        j.submittedAt = now.addingTimeInterval(-240)
        return j
    }

    func done(_ job: ResourceJob, _ gib: UInt64, age: Double = 60) -> ResourceJob {
        var past = job
        past.id = UUID()
        past.state = .completed
        past.peakBytes = gib << 30
        var reading = RunObservation()
        reading.samples = 40
        reading.cpu = 0.1
        reading.hostGPU = 0.12
        past.observation = reading
        past.finishedAt = now.addingTimeInterval(-age)
        past.startedAt = past.finishedAt!.addingTimeInterval(-45)
        return past
    }

    func metrics(_ offset: Double = 0, gib: UInt64 = 48, pressure: String = "normal") -> ResourceMetrics {
        var m = ResourceMetrics(cpuLoad: 0.1, memoryPressure: pressure, thermal: "nominal",
                                memoryBytes: 64 << 30, swapBytes: 0, gpuLoad: 0.1, measuredAt: now.addingTimeInterval(offset))
        m.reclaimableBytes = gib << 30
        m.diskFreeBytes = 100 << 30
        return m
    }

    func queue() -> ResourceQueue {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ResourceQueue(directory: dir)
    }

    func testKnowledgeSurvivesUnrelatedFailuresAndRestart() throws {
        let q = queue()
        let build = job()
        for peak in [1, 1, 20] as [UInt64] { try q.submit(done(build, peak, age: 180)) }
        for i in 1...105 {
            var next = done(job(project: "Other"), 1, age: Double(i))
            next.state = .failed
            try q.submit(next)
        }
        let fresh = ResourceQueue(directory: q.directory)
        let state = try fresh.currentState()
        XCTAssertEqual(state.jobs.count, 100)
        XCTAssertEqual(state.budget(for: build).gib, 25)
        try fresh.submit(build)
        XCTAssertEqual(try fresh.claimCommand(build.id, owner: owner, metrics: metrics()).job.admittedGiB, 25)
    }

    func testHighPeaksRaiseImmediatelyAndDecayGraduallyByCompletion() {
        let build = job()
        var state = QueueState()
        state.jobs = [done(build, 24, age: 1)]
        XCTAssertEqual(state.budget(for: build).gib, 30)
        state.jobs += (0..<10).map { done(build, 1, age: Double(150 - $0 * 10)) }
        XCTAssertEqual(state.budget(for: build).gib, 30)
        state.jobs[0].finishedAt = now.addingTimeInterval(-210)
        let next = state.budget(for: build).gib
        XCTAssertGreaterThan(next, 4)
        XCTAssertLessThan(next, 30)
    }

    func testFullForecastForParallelWorkInBothDirectionsAndSoloProgress() {
        let render = job(.render)
        let build = job()
        var state = QueueState()
        state.jobs = (0..<3).map { _ in done(render, 48) } + [render, build]
        XCTAssertNil(state.blockReason(for: render.id, metrics: metrics(gib: 1)))
        for (i, j, admitted) in [(3, 4, 60), (4, 3, 8)] {
            state.jobs[i].state = .running
            state.jobs[i].admittedGiB = admitted
            state.jobs[i].startedAt = now.addingTimeInterval(-90)
            XCTAssertEqual(state.blockReason(for: state.jobs[j].id, metrics: metrics(gib: 48)), "Insufficient estimated RAM budget")
            state.jobs[i].state = .waiting
        }
    }

    func testLateSampleCannotBackdateRecovery() throws {
        let q = queue()
        let a = job(.render), b = job()
        try q.submit(a)
        try q.submit(b)
        XCTAssertNotNil(try q.claim(a.id, owner: owner, metrics: metrics(-1, pressure: "warning")))
        XCTAssertNotNil(try q.claim(b.id, owner: owner, metrics: metrics(-100)))
        XCTAssertNotNil(try q.claim(a.id, owner: owner, metrics: metrics()))
        XCTAssertNotNil(try q.claim(a.id, owner: owner, metrics: metrics(89)))
        XCTAssertNil(try q.claim(a.id, owner: owner, metrics: metrics(90)))
    }
}

extension EngineRegressionTests {
    func testProfilesRejectPartialMeasurementsAndSeparateTasks() {
        var build = job()
        build.task = "test"
        var s = QueueState()
        s.jobs = (0..<3).map { _ in done(build, 1) }
        XCTAssertEqual(s.budget(for: build).gib, 4)
        s.jobs[0].observation?.incomplete = true
        XCTAssertEqual(s.budget(for: build).gib, 8)
        s.jobs[0].peakBytes = 16 << 30
        XCTAssertEqual(s.budget(for: build).gib, 20)
        build.task = "archive"
        XCTAssertEqual(s.budget(for: build).runs, 0)
        build.workload = "other"
        s.jobs = (0..<4).map { _ in done(build, 1) }
        XCTAssertEqual(s.budget(for: build).gib, 8)
        build.workload = "swift"
        s.jobs = (0..<4).map { _ in done(build, 1, age: 31 * 86400) }
        XCTAssertEqual(s.budget(for: build).gib, 8)
    }

    func testPredictionsAndFeedbackRecoverAfterCleanRuns() throws {
        let j = job()
        var s = QueueState()
        s.jobs = (0..<3).map { done(j, 2, age: Double(100 - $0 * 10)) }
        s.jobs[2].observation?.cpu = 0.7
        for i in s.jobs.indices { s.jobs[i].observation?.gpu = 0.24 }
        let p = s.budget(for: j)
        XCTAssertGreaterThan(try XCTUnwrap(p.cpu), 0.30) // recent readings carry more weight
        XCTAssertEqual(try XCTUnwrap(p.gpu), 0.24, accuracy: 0.001)
        XCTAssertEqual(p.duration, 45)
        var problem = done(j, 3, age: 40)
        problem.state = .failed
        problem.observation?.stressed = true
        s.jobs.append(problem)
        XCTAssertTrue(s.budget(for: j).cautious)
        s.jobs += (0..<3).map { done(j, 1, age: Double(30 - $0 * 10)) }
        XCTAssertFalse(s.budget(for: j).cautious)
        var slow = done(j, 2, age: 1)
        slow.overlapped = true
        slow.forecast = p
        slow.startedAt = now.addingTimeInterval(-150)
        s.jobs.append(slow)
        XCTAssertTrue(s.budget(for: j).cautious)
    }

    func testCorruptedLearningDoesNotStrandJobsOrPermitOverlap() throws {
        let q = queue()
        var active = job()
        active.state = .running
        active.startedAt = now.addingTimeInterval(-30)
        try q.submit(active)
        let url = q.directory.appendingPathComponent("learning-v1.json")
        let bytes = Data("damaged".utf8)
        try bytes.write(to: url)
        let b = job()
        try q.submit(b)
        XCTAssertTrue(try q.currentState().learningUnavailable)
        XCTAssertNotNil(try q.claim(b.id, owner: owner, metrics: metrics()))
        try q.finish(active.id, owner: owner, code: 0, cancelled: false, peakBytes: 2 << 30)
        XCTAssertNil(try q.claim(b.id, owner: owner, metrics: metrics()))
        XCTAssertEqual(try Data(contentsOf: url), bytes)
    }

    func testLivePeakAndStaleOrSuspendedReadingsPreventOverbooking() throws {
        let q = queue()
        var a = job()
        a.state = .running
        a.startedAt = now.addingTimeInterval(-60)
        let b = job()
        try q.submit(a)
        try q.submit(b)
        var stale = metrics()
        stale.measuredUptime = 0
        XCTAssertNotNil(try q.claim(b.id, owner: owner, metrics: stale))
        try q.updateRun(a.id, owner: owner, peak: 1 << 30, observation: RunObservation(), suspended: true)
        XCTAssertNotNil(try q.claim(b.id, owner: owner, metrics: metrics()))
        try q.updateRun(a.id, owner: owner, peak: 40 << 30, observation: RunObservation(), suspended: false)
        XCTAssertEqual(try q.claim(b.id, owner: owner, metrics: metrics()), "Insufficient estimated RAM budget")
    }

    func testOneShortBuildBackfillsLongExternalBlockButCannotStarveHead() throws {
        let q = queue()
        let first = job(.render)
        let b = job()
        for i in 0..<3 {
            var past = done(b, 1, age: Double(100 - i * 10))
            past.startedAt = past.finishedAt!.addingTimeInterval(-10)
            try q.submit(past)
        }
        try q.submit(first)
        try q.submit(b)
        var busy = metrics()
        busy.gpuLoad = 0.95
        XCTAssertNil(try q.claim(b.id, owner: owner, metrics: busy))
        try q.finish(b.id, owner: owner, code: 0, cancelled: false)
        let second = job()
        try q.submit(second)
        XCTAssertEqual(try q.claim(second.id, owner: owner, metrics: busy), "Waiting for earlier job")
        XCTAssertNil(try q.claim(first.id, owner: owner, metrics: metrics()))
    }

    func testDevicePairsRequireCleanRehearsalLocksAndContinuousHeadroom() throws {
        for otherKind in [JobClass.simulator, .emulator] {
            var a = job(.simulator)
            a.task = "test"
            a.buildKey = "ios-a"
            a.deviceKey = "device-a"
            var b = job(otherKind, project: "Other")
            b.task = "test"
            b.buildKey = "root-b"
            b.deviceKey = "device-b"
            let q = queue()
            for i in 0..<3 {
                try q.submit(done(a, 1, age: Double(210 - i * 10)))
                try q.submit(done(b, 1, age: Double(210 - i * 10)))
            }
            a.state = .running
            a.startedAt = now.addingTimeInterval(-32)
            a.livePeakBytes = 1 << 30
            a.observation = done(a, 1).observation
            try q.submit(a)
            try q.submit(b)
            func poll(_ job: ResourceJob, _ time: Double) throws -> String? {
                if try q.job(a.id).state == .running {
                    try q.updateRun(a.id, owner: owner, peak: 1 << 30, observation: done(a, 1).observation!,
                                    sampledAt: now.addingTimeInterval(time))
                }
                return try q.claim(job.id, owner: owner, metrics: metrics(time))
            }
            for i in 0..<12 { XCTAssertEqual(try poll(b, Double(i)), QueueState.stabilizing) }
            XCTAssertEqual(try poll(b, 12), QueueState.shadowing)
            XCTAssertTrue(try q.job(b.id).observedDeviceOpportunity)
            try q.finish(a.id, owner: owner, code: 0, cancelled: false, peakBytes: 1 << 30, observation: done(a, 1).observation)
            XCTAssertNil(try poll(b, 13))
            try q.finish(b.id, owner: owner, code: 0, cancelled: false, peakBytes: 2 << 30, observation: done(b, 2).observation)
            a.id = UUID()
            b.id = UUID()
            try q.submit(a)
            try q.submit(b)
            for i in 14...25 { XCTAssertNotNil(try poll(b, Double(i))) }
            var hot = metrics(26)
            hot.thermal = "fair"
            XCTAssertNotNil(try q.claim(b.id, owner: owner, metrics: hot))
            XCTAssertEqual(try poll(b, 27), QueueState.stabilizing)
            XCTAssertEqual(try poll(b, 34), QueueState.stabilizing) // gap resets
            for i in 35...45 { XCTAssertNotNil(try poll(b, Double(i))) }
            var ready = try q.currentState()
            XCTAssertNil(ready.blockReason(for: b.id, metrics: metrics(46)))
            for key in [nil, "device-a", "DEVICE-A"] {
                ready.jobs[ready.jobs.count - 1].deviceKey = key
                XCTAssertNotNil(ready.blockReason(for: b.id, metrics: metrics(46)))
            }
            ready = try q.currentState()
            ready.jobs[ready.jobs.count - 1].buildKey = "ios-a"
            XCTAssertNotNil(ready.blockReason(for: b.id, metrics: metrics(46)))
            var swap = metrics(46)
            swap.swapBytes = 512 << 20
            XCTAssertNotNil(try q.currentState().blockReason(for: b.id, metrics: swap))
            XCTAssertNotNil(try q.currentState().blockReason(for: b.id, metrics: metrics(46, gib: 15)))
            XCTAssertNil(try poll(b, 46))
            XCTAssertTrue(try q.runningJobs().allSatisfy { $0.overlapped == true })
            XCTAssertEqual(try q.runningJobs().count, 2)
        }
    }
}

extension EngineRegressionTests {
    func testBoundedHistoryAcrossProjectsAndTime() throws {
        var history = LearningHistory()
        for project in 0..<140 {
            let item = job(project: "Project\(project)")
            history.absorb((0..<40).map { done(item, 1, age: Double((140 - project) * 86400 + $0 * 20)) })
        }
        let data = try JSONEncoder().encode(history)
        let loaded = try JSONDecoder().decode(LearningHistory.self, from: data)
        XCTAssertEqual(history, loaded)
        XCTAssertEqual(loaded.profiles.count, 128)
        XCTAssertTrue(loaded.profiles.values.allSatisfy { $0.count == 16 })
        XCTAssertNotNil(loaded.profiles[ProfileKey(job(project: "Project139"))])
        XCTAssertNil(loaded.profiles[ProfileKey(job(project: "Project0"))])
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Private"))
        print("5,600 runs across 140 profiles, \(data.count) bytes retained")
    }

    func testTaskMigrationAndSmallBuildServiceLaunchers() {
        var j = job()
        var state = QueueState()
        state.jobs = [done(j, 26)]
        j.task = "test"
        XCTAssertEqual(state.budget(for: j).gib, 33)
        state.jobs += (0..<3).map { _ in done(j, 1) }
        XCTAssertEqual(state.budget(for: j).gib, 4)
        j.workload = "gradlew"
        state.jobs = (0..<3).map { _ in
            var tiny = done(j, 1)
            tiny.peakBytes = 90 << 20
            return tiny
        }
        XCTAssertEqual(state.budget(for: j).gib, 8)
    }

    func testPressureDuringExecutionAffectsNextDecisionEvenAfterRestart() throws {
        let q = queue()
        let j = job()
        try q.submit(j)
        XCTAssertNil(try q.claim(j.id, owner: owner, metrics: metrics()))
        let observation = try XCTUnwrap(done(j, 1).observation)
        try q.updateRun(j.id, owner: owner, peak: 2 << 30, observation: observation, pressure: metrics(1, pressure: "warning"))
        try q.finish(j.id, owner: owner, code: 0, cancelled: false, peakBytes: 2 << 30, observation: observation)
        let restarted = ResourceQueue(directory: q.directory)
        let state = try restarted.currentState()
        XCTAssertTrue(state.jobs[0].observation?.stressed == true)
        XCTAssertGreaterThan(state.budget(for: j).gib, 8)
        XCTAssertTrue(state.budget(for: j).cautious)
    }
}

extension EngineRegressionTests {
    func testIncompleteSamplesCannotDisplaceVerifiedHighPeaks() {
        let j = job()
        var state = QueueState()
        state.jobs = [done(j, 20, age: 100)]
        state.jobs += (0..<40).map { i in
            var past = done(j, 1, age: Double(i))
            past.observation?.incomplete = true
            return past
        }
        XCTAssertEqual(state.budget(for: j).gib, 25)
        XCTAssertEqual(state.budget(for: j).reliableRuns, 1)
    }

    func testLearnedCPUGPUAndBuildLockAreIndependentGates() {
        var other = job(project: "Other")
        other.state = .running
        other.startedAt = now.addingTimeInterval(-60)
        other.buildKey = "shared"
        var next = job()
        next.buildKey = "SHARED"
        var state = QueueState()
        state.jobs = [other, next]
        XCTAssertEqual(state.blockReason(for: next.id, metrics: metrics()), "Build root in use")
        state.jobs[1].buildKey = "separate"
        XCTAssertNil(state.blockReason(for: next.id, metrics: metrics()))
        state.jobs += (0..<3).map { _ in
            var past = done(next, 3)
            past.observation?.cpu = 0.87
            return past
        }
        XCTAssertEqual(state.blockReason(for: next.id, metrics: metrics()), "Predicted CPU load is high")
        for i in 2..<5 {
            state.jobs[i].observation?.cpu = 0.05
            state.jobs[i].observation?.gpu = 0.82
        }
        XCTAssertEqual(state.blockReason(for: next.id, metrics: metrics()), "Predicted GPU load is high")
    }

    func testHistoryCacheSeesOtherWritersAndUnlabelledLegacyEntries() throws {
        let q = queue()
        let other = ResourceQueue(directory: q.directory)
        let build = job()
        for i in 0...2 { try q.submit(done(build, 1, age: Double(50 + i))) }
        XCTAssertEqual(try other.currentState().budget(for: build).gib, 4)
        try q.submit(done(build, 15, age: 10))
        let file = q.directory.appendingPathComponent("queue.json")
        // Simulate an older client rewriting the queue without the past entries.
        try JSONEncoder().encode(QueueState()).write(to: file, options: .atomic)
        XCTAssertEqual(try other.currentState().budget(for: build).gib, 19)
        let withNoTelemetry = done(build, 1)
        var legacy = withNoTelemetry
        legacy.observation = nil
        var state = QueueState()
        state.jobs = (0..<3).map { _ in var old = legacy; old.id = UUID(); return old }
        XCTAssertEqual(state.budget(for: build).gib, 8)
    }
}
