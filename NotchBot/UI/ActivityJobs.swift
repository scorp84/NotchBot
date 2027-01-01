import Foundation
import ResourceCore

extension ResourceJob {
    var agentDisplayName: String { Harness.named(agent)?.displayName ?? agent }
}

struct ActivityJobLink: Identifiable {
    let job: ResourceJob
    let sessionID: String?
    let position: Int?
    let reason: String?
    let ambiguous: Bool

    var id: UUID { job.id }

    /// Queue metadata identifies a project and harness, not a particular conversation.
    /// Attach a branch only when the pair identifies a single active session.
    static func links(for queue: QueueState, metrics: ResourceMetrics, sessions: [AgentSession]) -> [Self] {
        let active = sessions.filter { $0.state == .working || $0.state == .waiting }
        let running = queue.running.map { link($0, position: nil, reason: nil, sessions: active) }
        let waiting = queue.waiting.enumerated().map { index, job in
            link(job, position: index + 1, reason: queue.blockReason(for: job.id, metrics: metrics), sessions: active)
        }
        return running + waiting
    }

    private static func link(
        _ job: ResourceJob, position: Int?, reason: String?, sessions: [AgentSession]
    ) -> Self {
        let candidates = sessions.filter {
            Harness.named(job.agent) == $0.harness && matchesProject(job.project, session: $0)
        }
        return Self(
            job: job, sessionID: candidates.count == 1 ? candidates.first?.id : nil,
            position: position, reason: reason, ambiguous: candidates.count > 1
        )
    }

    private static func matchesProject(_ project: String, session: AgentSession) -> Bool {
        let name = project.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return false }
        if name.hasPrefix("/") {
            guard let cwd = session.cwd else { return false }
            return URL(fileURLWithPath: name).standardizedFileURL.path
                == URL(fileURLWithPath: cwd).standardizedFileURL.path
        }
        // A monitor falls back to the harness name when it has no workspace.
        if session.cwd == nil, Harness.named(session.project) == session.harness { return false }
        return equal(name, session.project)
    }

    private static func equal(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(b.trimmingCharacters(in: .whitespacesAndNewlines), options: .caseInsensitive) == .orderedSame
    }
}

struct ActivityJobTotals {
    let cpu: Double?
    let memoryBytes: UInt64?
    let includesSession: Bool

    init?(jobs: [ActivityJobLink], readings: [UUID: JobUsage], session: ProcessUsage? = nil) {
        let running = jobs.filter { $0.job.state == .running }
        let samples = running.compactMap { readings[$0.id] }
        guard session != nil || !running.isEmpty, running.count == samples.count,
              samples.allSatisfy({ !$0.processes.isEmpty }) else { return nil }
        // Reservations and managed jobs may overlap. Leave the cell empty if any
        // contributing process also appears in another job's sampled process list.
        let pids = samples.flatMap { $0.processes.map(\.pid) } + [session?.pid].compactMap { $0 }
        let linkedIDs = Set(running.map(\.id))
        let otherPIDs = Set(readings.filter { !linkedIDs.contains($0.key) }.values.flatMap { $0.processes.map(\.pid) })
        guard Set(pids).count == pids.count, otherPIDs.isDisjoint(with: pids) else { return nil }

        includesSession = session != nil
        let count = samples.count + (includesSession ? 1 : 0)
        let loads = (samples.map(\.cpu) + [session?.cpu]).compactMap { $0 }
        let completeCPU = loads.count == count && samples.allSatisfy {
            $0.processes.allSatisfy { $0.cpu != nil }
        }
        cpu = completeCPU ? min(1, loads.reduce(0, +)) : nil
        let memory = (samples.map(\.memoryBytes) + [session?.memoryBytes]).compactMap { $0 }
        memoryBytes = memory.count == count ? Self.totalMemory(memory) : nil
    }

    private static func totalMemory(_ values: [UInt64]) -> UInt64? {
        var total: UInt64 = 0
        for value in values {
            let (next, overflow) = total.addingReportingOverflow(value)
            guard !overflow else { return nil }
            total = next
        }
        return total
    }
}
