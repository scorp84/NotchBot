import Foundation

/// Only coarsened reasons are retained. The timestamp changes on transitions, not every poll.
public struct WaitHistory: Codable, Equatable {
    public private(set) var seconds: [String: Double] = [:]
    private var since: Date?
    private var current: String?

    mutating func record(_ reason: String?, at time: Date) {
        let next = reason.map(Self.category)
        guard next != current else { return }
        if let current, let since {
            seconds[current, default: 0] += max(0, time.timeIntervalSince(since))
        }
        since = time
        current = next
    }

    private static func category(_ text: String) -> String {
        if text.contains("pressure") { return "Memory pressure" }
        if text.contains("CPU") || text.contains("GPU") { return "CPU / GPU" }
        if text.contains("GiB") || text.contains("RAM") || text.contains("Memory") { return "RAM" }
        if text.contains("temperature") || text.contains("cool") { return "Thermal" }
        if text.contains("device") || text.contains("Device") { return "Device / peak" }
        if text.contains("earlier") { return "Queue order" }
        if text.contains("paused") { return "Pause" }
        if text.contains("Unmanaged") { return "Other workloads" }
        if text.contains("Build root") { return "Build root" }
        return "Other limits"
    }
}

struct DeviceTrial: Codable, Equatable {
    var other: UUID
    var since: Date
    var last: Date
    var swap: UInt64

    func continuous(_ active: ResourceJob, _ m: ResourceMetrics) -> Bool {
        guard let bytes = m.swapBytes, other == active.id,
              (0...4).contains(m.measuredAt.timeIntervalSince(last)) else { return false }
        return bytes <= swap || bytes - swap < 256 << 20
    }
}

extension ResourceJob {
    public static func validKey(_ value: String) -> Bool {
        (1...80).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
        } && ![".", "..", "unknown", "none", "default"].contains(value.lowercased())
    }

    func independent(of other: ResourceJob) -> Bool {
        guard let a = deviceKey, let b = other.deviceKey, let c = buildKey, let d = other.buildKey,
              [a, b, c, d].allSatisfy(Self.validKey) else { return false }
        return a.lowercased() != b.lowercased() && c.lowercased() != d.lowercased()
    }

    mutating func noteWait(_ reason: String?, at time: Date) {
        if waitHistory == nil && reason != nil { waitHistory = WaitHistory() }
        waitHistory?.record(reason, at: time)
    }

    mutating func markStressed() {
        if observation == nil { observation = RunObservation() }
        observation?.stressed = true
    }
}

extension QueueState {
    static let stabilizing = "Measuring stable device headroom"
    static let shadowing = "Device pair eligible · observing a solo run first"

    /// A declaration of different locks is necessary but never sufficient.
    func deviceBlock(_ job: ResourceJob, _ other: ResourceJob, _ next: RAMBudget, _ active: RAMBudget,
                     _ m: ResourceMetrics) -> String? {
        guard job.hasProfile, other.hasProfile,
              [job, other].allSatisfy({ $0.task != nil || ResourceJob.toolFamilies.contains($0.workload ?? "") }),
              next.reliableRuns >= 3, active.reliableRuns >= 3,
              let cpu = next.cpu, let currentCPU = active.cpu,
              let gpu = next.hostGPU, let currentGPU = active.hostGPU,
              let duration = active.duration, next.duration != nil,
              !active.cautious, !next.cautious else { return "Learning device profiles · solo runs required" }
        guard let start = other.startedAt, m.measuredAt.timeIntervalSince(start) >= 20,
              m.measuredAt.timeIntervalSince(start) < duration * 2,
              let reading = other.lastReading, (0...8).contains(m.measuredAt.timeIntervalSince(reading)),
              let samples = other.observation, samples.samples >= 3, !samples.incomplete,
              let observed = other.livePeakBytes, observed > 0 else { return "Waiting for a stable device workload" }
        guard m.thermal == "nominal", m.swapBytes != nil, m.diskFreeBytes != nil,
              m.cpuLoad <= 0.30, let liveGPU = m.gpuLoad, liveGPU <= 0.35,
              max(m.cpuLoad, currentCPU) + cpu <= 0.70, max(liveGPU, currentGPU) + gpu <= 0.65
        else { return "Waiting for device CPU and GPU reserves" }
        return nil
    }

    func deviceTrialBlock(_ job: ResourceJob, _ other: ResourceJob, _ m: ResourceMetrics) -> String? {
        guard let trial = job.trial, trial.continuous(other, m),
              m.measuredAt.timeIntervalSince(trial.since) >= 12 else { return Self.stabilizing }
        // The first eligible pairing remains sequential through completion. Learn only
        // from a successful rehearsal for these two profiles, never from poll counts.
        let peer = ProfileKey(other)
        guard runs(for: job).contains(where: {
            $0.shadowPeer == peer && $0.trusted && m.measuredAt.timeIntervalSince($0.end) <= 14 * 86_400
        }) else { return Self.shadowing }
        return nil
    }

    mutating func noteDecision(index: Int, reason: String?, metrics: ResourceMetrics) {
        jobs[index].noteWait(reason, at: metrics.measuredAt)
        guard (reason == Self.stabilizing || reason == Self.shadowing), let other = running.first,
              let bytes = metrics.swapBytes else { jobs[index].trial = nil; return }
        if reason == Self.shadowing {
            jobs[index].shadowPeer = ProfileKey(other)
            jobs[index].shadowSource = other.id
        }
        if jobs[index].trial?.continuous(other, metrics) == true {
            jobs[index].trial?.last = metrics.measuredAt
        } else {
            jobs[index].trial = DeviceTrial(other: other.id, since: metrics.measuredAt,
                                            last: metrics.measuredAt, swap: bytes)
        }
    }
}

extension ResourceJob {
    mutating func mergeObservation(_ sample: RunObservation?) {
        guard var sample else { return }
        if observation?.stressed == true { sample.stressed = true }
        observation = sample
    }
}
