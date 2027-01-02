import XCTest
@testable import ResourceCore

final class ReservationBudgetTests: XCTestCase {
    private func reservation() throws -> ResourceJob {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: "Build", agent: "Claude", project: "Maps", kind: .build,
                              owner: owner, mode: .reservation)
        job.workload = "xcodebuild"
        return job
    }

    private func history(_ job: ResourceJob, _ peaks: [UInt64], _ source: PeakSource?) -> [ResourceJob] {
        peaks.map { peak in
            var past = job
            past.id = UUID()
            past.agent = "Codex"
            past.state = .completed
            past.peakBytes = peak << 30
            past.peakSource = source
            if source != .reported {
                var observation = RunObservation()
                observation.samples = 5
                past.observation = observation
            }
            return past
        }
    }

    func testEligibilityAndIsolation() throws {
        var state = QueueState()
        let job = try reservation()
        state.jobs = history(job, [4, 12], .observed)
        for status in [JobState.failed, .cancelled, .interrupted, .running] {
            var bad = try XCTUnwrap(history(job, [32], .observed).first)
            bad.state = status
            state.jobs.append(bad)
        }
        state.jobs += history(job, [32], nil)
        XCTAssertEqual(state.budget(for: job).runs, 2)
        XCTAssertEqual(state.budget(for: job).gib, 15)
        state.jobs += history(job, [8], .observed)
        XCTAssertEqual(state.budget(for: job).gib, 15)
        var other = job
        other.mode = .managedCommand
        XCTAssertEqual(state.budget(for: other).gib, 15)
        other = job; other.project = "Other"
        XCTAssertEqual(state.budget(for: other).runs, 0)
        other = job; other.kind = .simulator
        XCTAssertEqual(state.budget(for: other).runs, 0)
        for tool in [nil, "swift", "other"] {
            other = job; other.workload = tool
            XCTAssertEqual(state.budget(for: other).runs, 0)
        }
    }

    func testReportsCannotLowerMeasuredBudget() throws {
        var state = QueueState()
        let job = try reservation()
        var command = job
        command.mode = .managedCommand
        let tiny = Array(repeating: UInt64(1), count: 10)
        state.jobs = history(job, tiny, .reported)
        XCTAssertEqual(state.budget(for: job).gib, 8)
        state.jobs = history(job, tiny, .observed)
        XCTAssertEqual(state.budget(for: job).gib, 4)
        XCTAssertEqual(state.budget(for: command).gib, 8)
        state.jobs = history(command, [8, 12, 4], nil) + history(job, tiny, .observed) + history(job, tiny, .reported)
        XCTAssertEqual(state.budget(for: job).gib, 15)
        XCTAssertEqual(state.budget(for: command).gib, 15)
        XCTAssertEqual(state.budget(for: job).runs, 10)
    }

    func testReleaseRequiresSuccessfulGrantedProfileAndOwner() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let queue = ResourceQueue(directory: dir)
        let peak = try XCTUnwrap(ReservationPeak(bytes: 1 << 30, samples: 3, source: .reported))
        XCTAssertNil(ReservationPeak(bytes: 0, samples: 3, source: .reported))
        XCTAssertNil(ReservationPeak(bytes: .max, samples: 3, source: .reported))
        XCTAssertNil(ReservationPeak(bytes: 1024, samples: 2, source: .reported))
        for scenario in ["waiting", "failed", "cancelled", "legacy", "short", "success"] {
            var job = try reservation()
            job.startedAt = Date().addingTimeInterval(scenario == "short" ? 0 : -5)
            if scenario != "waiting" { job.state = .running }
            if scenario == "legacy" { job.workload = nil }
            try queue.submit(job)
            if scenario == "cancelled" { try queue.cancel(job.id) }
            let stranger = ProcessIdentity(pid: 0, startSeconds: 0, startMicroseconds: 0)
            XCTAssertThrowsError(try queue.releaseReservation(job.id, owner: stranger, success: true, measurement: peak))
            try queue.releaseReservation(job.id, owner: job.owner, success: scenario != "failed", measurement: peak)
            try queue.releaseReservation(job.id, owner: job.owner, success: true, measurement: peak)
            let saved = try queue.job(job.id)
            XCTAssertEqual(saved.peakBytes, scenario == "success" ? 1 << 30 : nil, scenario)
            XCTAssertTrue(saved.state.terminal)
        }
    }
}
