import Foundation
import Darwin

/// A verified process group plus still-attached descendants that changed groups.
/// Attribution only. Signals and cleanup are always limited to the original group.
struct ProcessTree {
    let processes: [JobProcessReading]
    let bytes: UInt64
    let complete: Bool

    static func read(group: Int32, parent: Int32? = nil, leader: ProcessIdentity? = nil) -> Self? {
        var complete = true
        var members = JobProcessReading.groupMembers(group, includeApps: false, complete: &complete)
        guard !members.isEmpty, members.allSatisfy({ $0.stillBelongs(to: group) }) else { return nil }
        if let root = members.first(where: { $0.pid == group }) {
            if let parent, root.parentPID != parent { return nil }
            if let leader, root.identity != leader { return nil }
        } else if leader != nil { return nil }

        var seen = Set(members.map(\.pid))
        var children = [Int32](repeating: 0, count: 256)
        var index = 0
        while index < members.count && index < 512 {
            let process = members[index]
            index += 1
            let count = children.withUnsafeMutableBytes {
                proc_listchildpids(process.pid, $0.baseAddress, Int32($0.count))
            }
            if count < 0 || count >= children.count { complete = false }
            guard count > 0 else { continue }
            for pid in children.prefix(Int(count)) where !seen.contains(pid) {
                guard members.count < 512 else { complete = false; break }
                guard let child = JobProcessReading.read(pid: pid, includeApp: false),
                      child.parentPID == process.pid, process.identity.isAlive, child.identity.isAlive else {
                    complete = false
                    continue
                }
                members.append(child)
                seen.insert(pid)
            }
        }
        if index < members.count { complete = false }
        var total: UInt64 = 0
        for member in members {
            guard let bytes = member.memoryBytes, bytes <= UInt64.max - total else { complete = false; continue }
            total += bytes
        }
        guard total > 0 else { return nil }
        return Self(processes: members, bytes: total, complete: complete)
    }
}

/// One bounded set of baselines per running job, discarded after completion.
public final class RunMonitor {
    private let sampler = JobSampler()
    private var previous: [Int32: JobProcessReading] = [:]
    private var lastTime: UInt64?
    private var gpu: [Int32: (ProcessIdentity, GPUProcessReading)] = [:]
    private var gpuTime: UInt64?
    private var baselineSwap: UInt64?
    private var checks = 0, complete = 0
    private var lastPublished: Date?
    private var reportedPeak: UInt64?
    private var reportedStress = false
    private var lastPressure: String?
    private var reportedPartial = false
    public private(set) var observation = RunObservation()
    public private(set) var peak: UInt64?
    public private(set) var suspended = false
    public var measuredPeak: UInt64? { observation.samples >= 3 ? peak : nil }

    public init() {}

    public func sampleCommand(_ job: ResourceJob, queue: ResourceQueue) throws {
        guard job.state == .running, !job.isReservation, job.owner.pid == getpid(), job.owner.isAlive,
              let group = job.childGroup else { return }
        let tree = ProcessTree.read(group: group, parent: job.owner.pid)
        try sample(tree: tree, job: job, queue: queue)
    }

    func sample(tree: ProcessTree?, job: ResourceJob, queue: ResourceQueue) throws {
        let safety = ResourceMetrics.safetySample()
        let pressure = safety.memoryPressure
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        if let swap = safety.swapBytes {
            let low = min(baselineSwap ?? swap, swap)
            baselineSwap = low
            observation.swapGrowth = max(observation.swapGrowth, swap - low)
        }
        if pressure == "warning" || pressure == "critical" || safety.thermal == "serious" ||
            safety.thermal == "critical" || observation.swapGrowth >= 1 << 30 {
            observation.stressed = true
        }
        if let gpu = safety.gpuLoad { observation.hostGPU = max(observation.hostGPU ?? 0, gpu) }
        checks += 1
        let stopped = suspended
        if let tree {
            if tree.complete { complete += 1 }
            observation.samples += 1
            peak = max(peak ?? 0, tree.bytes)
            suspended = tree.processes.contains(where: \.suspended)
            sampleLoad(tree.processes, at: now)
        }
        observation.incomplete = complete * 5 < checks * 4
        // Publish only meaningful changes. The final precise peak is saved on exit.
        let grew = (peak ?? 0) > (reportedPeak ?? 0) + (256 << 20)
        let pressureChange = lastPressure != pressure && (pressure != "normal" || lastPressure != nil)
        let heartbeat = job.deviceKey != nil && job.buildKey != nil && tree != nil &&
            safety.measuredAt.timeIntervalSince(lastPublished ?? .distantPast) >= 5
        if heartbeat || pressureChange || (reportedPeak == nil && peak != nil) || grew || suspended != stopped ||
            observation.stressed != reportedStress || reportedPartial != observation.incomplete {
            try queue.updateRun(job.id, owner: job.owner, peak: peak, observation: observation,
                                suspended: suspended, pressure: pressureChange ? safety : nil,
                                sampledAt: tree == nil ? nil : safety.measuredAt)
            if tree != nil { lastPublished = safety.measuredAt }
            reportedPeak = peak
            reportedStress = observation.stressed
            reportedPartial = observation.incomplete
        }
        lastPressure = pressure
    }

    private func sampleLoad(_ processes: [JobProcessReading], at now: UInt64) {
        let current = Dictionary(processes.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        if let lastTime, now > lastTime, now - lastTime <= 5_000_000_000 {
            let cpu = processes.compactMap { process -> Double? in
                guard let old = previous[process.pid], old.identity == process.identity else { return nil }
                return sampler.cpuFraction(current: process.cpuTicks, previous: old.cpuTicks,
                                           elapsed: Double(now - lastTime))
            }
            if !cpu.isEmpty { observation.cpu = max(observation.cpu ?? 0, min(1, cpu.reduce(0, +))) }
        }
        previous = current
        lastTime = now
        // Per-process AGX reads are expensive. Compare only matching identities and counters.
        if let gpuTime, now >= gpuTime, now - gpuTime < 3_000_000_000 { return }
        let readings = JobGPURegistry.sample(pids: Set(current.keys))
        var next: [Int32: (ProcessIdentity, GPUProcessReading)] = [:]
        for (pid, reading) in readings {
            if let identity = current[pid]?.identity, reading.hasCounters { next[pid] = (identity, reading) }
        }
        defer { gpu = next; gpuTime = now }
        guard let gpuTime, now > gpuTime, now - gpuTime < 10_000_000_000,
              !next.isEmpty, Set(next.keys) == Set(gpu.keys) else { return }
        var total = 0.0
        for (pid, entry) in next {
            guard let old = gpu[pid], entry.0 == old.0, let change = entry.1.delta(from: old.1) else { return }
            total += change
        }
        observation.gpu = max(observation.gpu ?? 0, min(1, total / Double(now - gpuTime)))
    }
}
