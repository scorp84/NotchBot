import Foundation
import ResourceCore

struct BudgetMonitor {
    private var since: [String: Date] = [:]
    private var previous: Date?

    mutating func evaluate(_ snapshot: QueueSnapshot, history: [ResourceMetrics], sessions: [AgentSession],
                           direct: [String: ProcessUsage], jobs: [UUID: JobUsage]) -> [String] {
        let metrics = snapshot.metrics
        let now = metrics.measuredAt
        let elapsed = now.timeIntervalSince(previous ?? now)
        if elapsed > 12 || elapsed < 0 { since.removeAll() }
        previous = now
        var live = Set<String>()
        var alerts = [String]()
        func check(_ key: String, _ active: Bool, _ seconds: TimeInterval, _ message: String) {
            guard active else { return }
            live.insert(key)
            if since[key] == nil { since[key] = now }
            if now.timeIntervalSince(since[key] ?? now) >= seconds { alerts.append(message) }
        }
        if let free = metrics.diskFreeBytes, free < 50_000_000_000 {
            alerts.append("\(free / 1_000_000_000) GB free · " + (free < 25_000_000_000 ? "New jobs held" : "Review Cleanup"))
        }
        if let swap = metrics.swapBytes, history.contains(where: {
            now.timeIntervalSince($0.measuredAt) <= 60 && $0.swapBytes.map { swap > $0 && swap - $0 >= 1 << 30 } == true
        }) { alerts.append("Swap grew by at least 1 GiB in the last minute") }
        check("pressure", metrics.memoryPressure != "normal", 15, "Memory pressure · new jobs held")
        let links = ActivityJobLink.links(for: snapshot.queue, metrics: metrics, sessions: sessions)
        func inspect(_ key: String, _ name: String, _ cpu: Double?, _ ram: UInt64?, _ count: Int) {
            check(key + "/cpu", !snapshot.queue.waiting.isEmpty && (cpu ?? 0) > 0.5, 120, name + " · CPU above 50% for 2 min")
            check(key + "/ram", (ram ?? 0) > 24 << 30, 60, name + " · RAM above 24 GiB for 1 min")
            check(key + "/count", count > 100, 30, name + " · \(count) processes")
        }
        var covered = Set<UUID>()
        for session in sessions {
            let attached = links.filter { $0.sessionID == session.id && $0.job.state == .running && !$0.job.isReservation }
            guard let totals = ActivityJobTotals(jobs: attached, readings: jobs, session: direct[session.id]) else { continue }
            covered.formUnion(attached.map(\.id))
            inspect(session.id, session.project + " · " + session.harness.displayName, totals.cpu, totals.memoryBytes,
                    attached.reduce(0) { $0 + (jobs[$1.id]?.processes.count ?? 0) })
        }
        for job in snapshot.queue.running where !covered.contains(job.id) {
            guard let usage = jobs[job.id] else { continue }
            inspect(job.id.uuidString, job.project + " · " + job.title, usage.cpu, usage.memoryBytes, usage.processes.count)
        }
        for job in snapshot.queue.running {
            guard let processes = jobs[job.id]?.processes, processes.count >= 6 else { continue }
            let byID = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
            let recursive = processes.contains { process in
                var current = process
                for _ in 1..<6 {
                    guard let parent = byID[current.parentPID], parent.name == process.name else { return false }
                    current = parent
                }
                return true
            }
            if recursive { alerts.append(job.project + " · six nested processes with the same name") }
        }
        since = since.filter { live.contains($0.key) }
        return alerts
    }
}

/// A surviving process is a lead for human review, never a reason to send a signal.
struct LeftoverMonitor {
    private struct Observation {
        let identity: ProcessIdentity
        let owner: ProcessIdentity
        let label: String
    }
    private var tracked: [Int32: Observation] = [:]

    mutating func update(queue: QueueState, jobs: [UUID: JobUsage], sessions: [String: ProcessUsage]) -> [String] {
        tracked = tracked.filter { $0.value.identity.isAlive }
        for job in queue.running where !job.isReservation {
            for process in jobs[job.id]?.processes ?? [] {
                guard let identity = ProcessIdentity.identify(process.pid) else { continue }
                tracked[process.pid] = Observation(identity: identity, owner: job.owner, label: job.project + " · " + process.name)
            }
        }
        for process in sessions.values {
            guard let owner = ProcessIdentity.identify(process.pid) else { continue }
            var pids = [Int32](repeating: 0, count: 256)
            let count = pids.withUnsafeMutableBytes { proc_listchildpids(process.pid, $0.baseAddress, Int32($0.count)) }
            guard count > 0 else { continue }
            for pid in pids where pid > 1 {
                guard let identity = ProcessIdentity.identify(pid), getpgid(pid) > 0 else { continue }
                tracked[pid] = Observation(identity: identity, owner: owner, label: process.name + " child")
            }
        }
        var result = tracked.values.filter { !$0.owner.isAlive && $0.identity.isAlive }
            .map { "\($0.label) · PID \($0.identity.pid) survived its owner" }
        for job in queue.running where !job.owner.isAlive && job.isReservation {
            result.append("\(job.project) · disconnected MCP reservation · check Queue")
        }
        return result.sorted()
    }
}
