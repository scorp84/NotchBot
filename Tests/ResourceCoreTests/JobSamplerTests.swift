import Darwin
import XCTest
@testable import ResourceCore

final class JobSamplerTests: XCTestCase {
    func testSessionSamplerIsPIDScopedAndClearsOldBaselines() throws {
        let sampler = JobSampler()
        let pid = getpid()
        let first = try XCTUnwrap(sampler.sampleSessions(pids: [pid])[pid])
        XCTAssertNil(first.cpu)
        XCTAssertGreaterThan(try XCTUnwrap(first.memoryBytes), 0)
        XCTAssertNotNil(sampler.sampleSessions(pids: [pid])[pid]?.cpu)
        XCTAssertTrue(sampler.sampleSessions(pids: []).isEmpty)
        XCTAssertNil(sampler.sampleSessions(pids: [pid])[pid]?.cpu)
    }

    func testManagedGroupReportsHierarchyAndCounterDeltas() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        let group = try launchGroup(script: "/bin/sleep 10 & while :; do :; done")
        defer { stopGroup(group) }
        let unrelated = try launchGroup(script: "exec /bin/sleep 10")
        defer { stopGroup(unrelated) }
        var job = ResourceJob(title: "Test job", agent: "Test", project: "NotchBot", kind: .build, owner: owner)
        job.state = .running
        job.childGroup = group

        let sampler = JobSampler()
        XCTAssertGreaterThan(try XCTUnwrap(sampler.sampleOwnedMemory(of: job)), 0)
        var reservation = job
        reservation.mode = .reservation
        XCTAssertNil(sampler.sampleOwnedMemory(of: reservation))
        let first = try XCTUnwrap(sampler.sample(jobs: [job])[job.id])
        XCTAssertNil(first.cpu)
        XCTAssertNil(first.gpu)

        Thread.sleep(forTimeInterval: 0.12)
        let second = try XCTUnwrap(sampler.sample(jobs: [job])[job.id])
        let leader = try XCTUnwrap(second.processes.first { $0.pid == group })
        XCTAssertEqual(leader.parentPID, owner.pid)
        XCTAssertTrue(second.processes.contains { $0.name == "sleep" && $0.parentPID == group })
        XCTAssertFalse(second.processes.contains { $0.pid == unrelated || $0.pid == owner.pid })
        XCTAssertGreaterThan(try XCTUnwrap(second.memoryBytes), 0)
        let cpu = try XCTUnwrap(second.cpu)
        XCTAssertGreaterThan(cpu, 0)
        XCTAssertLessThan(cpu, 2 / Double(ProcessInfo.processInfo.processorCount))

        XCTAssertTrue(sampler.sample(jobs: []).isEmpty)
        XCTAssertNil(sampler.sample(jobs: [job])[job.id]?.cpu)
    }

    func testUnattachedAndReservedJobsHaveUnknownUsage() throws {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: "Starting", agent: "Test", project: "NotchBot", kind: .build, owner: owner)
        job.state = .running
        var reservation = ResourceJob(title: "Native tool", agent: "Test", project: "NotchBot", kind: .simulator,
                                      owner: owner, mode: .reservation)
        reservation.state = .running
        reservation.childGroup = getpgrp()
        let waiting = ResourceJob(title: "Waiting", agent: "Test", project: "NotchBot", kind: .heavy, owner: owner)
        let usage = JobSampler().sample(jobs: [job, reservation, waiting])
        let unknown = JobUsage(cpu: nil, memoryBytes: nil, gpu: nil, processes: [])
        XCTAssertEqual(usage, [job.id: unknown, reservation.id: unknown])
    }

    func testGPUCounterDeltasRequireComparableClientsAndRows() {
        func reading(client: UInt64 = 10, queues: [UInt64]) -> GPUProcessReading {
            GPUProcessReading(clients: [client: GPUClientReading(queues: queues.map {
                GPUQueueReading(api: "Metal", nanoseconds: $0, lastSubmittedTime: nil)
            })])
        }
        let initial = reading(queues: [100, 400])
        XCTAssertEqual(initial.delta(from: initial), 0)
        XCTAssertEqual(reading(queues: [110, 430]).delta(from: initial), 40)
        XCTAssertNil(reading(queues: [99, 900]).delta(from: initial))
        XCTAssertNil(reading(queues: [520]).delta(from: initial))
        XCTAssertNil(reading(client: 11, queues: [110, 430]).delta(from: initial))
        XCTAssertNil(reading(queues: []).delta(from: reading(queues: [])))
    }

    func testQualitativeGPUUsesTwoComparableIntervals() {
        let idle = GPUInterval(nanoseconds: 0, elapsedNanoseconds: 100)
        let low = GPUInterval(nanoseconds: 15, elapsedNanoseconds: 100)
        let busy = GPUInterval(nanoseconds: 80, elapsedNanoseconds: 100)
        XCTAssertEqual(idle.level(including: idle), .idle)
        XCTAssertEqual(low.level(including: nil), .low)
        XCTAssertEqual(busy.level(including: idle), .medium)
        XCTAssertEqual(busy.level(including: busy), .high)
        XCTAssertEqual(JobGPURegistry.creatorPID("pid 123, app"), 123)
        XCTAssertNil(JobGPURegistry.creatorPID("pid 1234 app"))
        XCTAssertNil(JobGPURegistry.creatorPID("some app, pid 123"))
    }

    private func launchGroup(script: String) throws -> Int32 {
        var attr: posix_spawnattr_t?
        var status = posix_spawnattr_init(&attr)
        guard status == 0 else { throw POSIXError(.init(rawValue: status) ?? .EIO) }
        defer { posix_spawnattr_destroy(&attr) }
        status = posix_spawnattr_setpgroup(&attr, 0)
        guard status == 0 else { throw POSIXError(.init(rawValue: status) ?? .EIO) }
        status = posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP))
        guard status == 0 else { throw POSIXError(.init(rawValue: status) ?? .EIO) }
        var args: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sh"), strdup("-c"), strdup(script), nil]
        defer { args.forEach { free($0) } }
        var pid: pid_t = 0
        status = posix_spawn(&pid, "/bin/sh", nil, &attr, &args, environ)
        guard status == 0 else { throw POSIXError(.init(rawValue: status) ?? .EIO) }
        return pid
    }

    private func stopGroup(_ group: Int32) {
        _ = kill(-group, SIGKILL)
        var status: Int32 = 0
        while waitpid(group, &status, 0) < 0 && errno == EINTR {}
    }
}
