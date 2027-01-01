import XCTest
import ResourceCore
@testable import NotchBot

final class ActivityJobsTests: XCTestCase {
    func testLinksRequireBothHarnessAndProjectAndRetainQueuePositions() throws {
        let render = try job("Render", agent: " codex ", project: "Project A", state: .running)
        let external = try job("Sync", agent: "CLI", project: "Project A")
        let test = try job("Test", agent: "Grok Build", project: "Project B")
        let done = try job("Old test", agent: "Grok Build", project: "Project B", state: .completed)
        var queue = QueueState()
        queue.jobs = [render, external, test, done]
        queue.paused = true

        let links = ActivityJobLink.links(for: queue, metrics: metrics, sessions: [
            session("a", harness: .codex, project: "project a"),
            session("b", harness: .grokBuild, project: "Project B", state: .waiting),
        ])
        XCTAssertEqual(links.map(\.id), [render.id, external.id, test.id])
        XCTAssertEqual(links.map(\.sessionID), ["a", nil, "b"])
        XCTAssertEqual(links.map(\.position), [nil, 1, 2])
        XCTAssertEqual(links.map(\.reason), [nil, "Queue paused", "Queue paused"])
        XCTAssertFalse(links[1].ambiguous)
    }

    func testGrokBuildNamesLinkExistingJobsWithoutRelabelingOtherAgents() throws {
        let session = session("g", harness: .grokBuild, project: "Studio")
        var queue = QueueState()
        queue.jobs = try ["Cursor", "Grok Build", "grok-build", "GrokBuild", "Custom"].map {
            try job("Render", agent: $0, project: "Studio")
        }
        let links = ActivityJobLink.links(for: queue, metrics: metrics, sessions: [session])
        XCTAssertEqual(links.map(\.sessionID), ["g", "g", "g", "g", nil])
        XCTAssertEqual(queue.jobs.map(\.agentDisplayName), ["Grok Build", "Grok Build", "Grok Build", "Grok Build", "Custom"])
        XCTAssertTrue(Harness.grokBuild.matchesProcess("Cursor Helper"))
        XCTAssertTrue(Harness.grokBuild.matchesProcess("Grok Build"))
        XCTAssertFalse(Harness.grokBuild.matchesProcess("Grok Bot"))
        XCTAssertEqual(Harness.grokBuild.rawValue, "cursor")
    }

    func testTwoActiveConversationsRemainAmbiguousUnlessJobSpecifiesWorkspace() throws {
        let named = try job("Build", agent: "Codex", project: "Project")
        let specific = try job("Test", agent: "Codex", project: "/b/Project/./")
        var queue = QueueState()
        queue.jobs = [named, specific]
        let links = ActivityJobLink.links(for: queue, metrics: metrics, sessions: [
            session("a", harness: .codex, project: "Project", cwd: "/a/Project"),
            session("b", harness: .codex, project: "Project", cwd: "/b/Project"),
            session("c", harness: .codex, project: "Project", cwd: "/b/Project", state: .done),
        ])
        XCTAssertNil(links[0].sessionID)
        XCTAssertTrue(links[0].ambiguous)
        XCTAssertEqual(links[1].sessionID, "b")
        XCTAssertFalse(links[1].ambiguous)
    }

    func testTotalsOmitMissingReadingsAndOverlappingProcesses() throws {
        let first = try job("Build", agent: "Codex", project: "A", state: .running)
        let second = try job("Render", agent: "Codex", project: "A", state: .running)
        var queue = QueueState()
        queue.jobs = [first, second]
        let jobs = ActivityJobLink.links(for: queue, metrics: metrics, sessions: [
            session("a", harness: .codex, project: "A"),
        ])
        let firstSample = reading(pid: 17, cpu: 0.125, bytes: 250_000)
        let secondSample = reading(pid: 18, cpu: 0.25, bytes: 200_000)
        XCTAssertNil(ActivityJobTotals(jobs: jobs, readings: [first.id: firstSample]))
        XCTAssertNil(ActivityJobTotals(jobs: jobs, readings: [first.id: firstSample, second.id: firstSample]))
        XCTAssertNil(ActivityJobTotals(
            jobs: jobs, readings: [first.id: firstSample, second.id: secondSample, UUID(): secondSample]
        ))
        let totals = try XCTUnwrap(ActivityJobTotals(jobs: jobs, readings: [first.id: firstSample, second.id: secondSample]))
        XCTAssertEqual(totals.cpu, 0.375)
        XCTAssertEqual(totals.memoryBytes, 450_000)
    }

    func testDedicatedSessionWithoutJobAndNoDoubleCounting() throws {
        let sample = reading(pid: 17, cpu: 0.125, bytes: 250_000)
        let process = try XCTUnwrap(sample.processes.first)
        let totals = try XCTUnwrap(ActivityJobTotals(jobs: [], readings: [:], session: process))
        XCTAssertEqual(totals.cpu, 0.125)
        XCTAssertEqual(totals.memoryBytes, 250_000)
        XCTAssertTrue(totals.includesSession)
        XCTAssertNil(ActivityJobTotals(jobs: [], readings: [UUID(): sample], session: process))
        XCTAssertNil(ActivityJobTotals(jobs: [], readings: [:]))
    }

    private var metrics: ResourceMetrics {
        ResourceMetrics(cpuLoad: 0.1, memoryPressure: "normal", thermal: "nominal", memoryBytes: 32 * 1_073_741_824)
    }

    private func job(
        _ title: String, agent: String, project: String, state: JobState = .waiting
    ) throws -> ResourceJob {
        let owner = try XCTUnwrap(ProcessIdentity.identify(getpid()))
        var job = ResourceJob(title: title, agent: agent, project: project, kind: .build, owner: owner)
        job.state = state
        return job
    }

    private func session(
        _ id: String, harness: Harness, project: String, cwd: String? = nil, state: AgentState = .working
    ) -> AgentSession {
        AgentSession(id: id, harness: harness, title: id, project: project, cwd: cwd, state: state, lastActivity: Date())
    }

    private func reading(pid: Int32, cpu: Double, bytes: UInt64) -> JobUsage {
        JobUsage(cpu: cpu, memoryBytes: bytes, gpu: nil, processes: [
            ProcessUsage(pid: pid, parentPID: 1, name: "test", cpu: cpu, memoryBytes: bytes, gpu: nil),
        ])
    }
}
