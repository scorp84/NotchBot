import Darwin
import Foundation

/// Stateful counter baselines. Call from one actor or serial queue.
public final class JobSampler {
    private struct ProcessSample {
        let reading: JobProcessReading
        let gpu: GPUProcessReading?
        let gpuInterval: GPUInterval?
    }

    private struct JobSample {
        let group: Int32
        let leader: ProcessIdentity?
        let sampledAt: UInt64
        let processes: [Int32: ProcessSample]
        let gpuInterval: GPUInterval?
    }

    private let processorCount = Double(max(1, ProcessInfo.processInfo.processorCount))
    // proc_pid_rusage returns Mach ticks (125/3 ns per tick on the M5),
    // while clock_gettime_nsec_np and AGX counters are already nanoseconds.
    private let nanosecondsPerTick: Double = {
        var scale = mach_timebase_info_data_t()
        mach_timebase_info(&scale)
        return Double(scale.numer) / Double(scale.denom)
    }()
    private var previous: [UUID: JobSample] = [:]
    private var sessions: [Int32: (JobProcessReading, UInt64)] = [:]

    public init() {}

    /// The CLI owns exactly one group. It only needs the peak footprint,
    /// so avoid GPU registry scans, application paths and UI process trees.
    public func sampleOwnedMemory(of job: ResourceJob) -> UInt64? {
        guard job.state == .running, !job.isReservation, job.owner.pid == getpid(),
              job.owner.isAlive, let group = job.childGroup, group > 1 else { return nil }
        let members = JobProcessReading.groupMembers(group, includeApps: false)
        var total: UInt64 = 0
        for member in members {
            guard member.pid != group || member.parentPID == job.owner.pid,
                  member.stillBelongs(to: group), let bytes = member.memoryBytes,
                  bytes <= UInt64.max - total else { return nil }
            total += bytes
        }
        return total > 0 ? total : nil
    }

    /// Only for a dedicated process explicitly identified by a session monitor.
    /// Never charge an IDE's entire process group to one conversation.
    public func sampleSessions(pids: Set<Int32>) -> [Int32: ProcessUsage] {
        var readings: [Int32: ProcessUsage] = [:]
        var next: [Int32: (JobProcessReading, UInt64)] = [:]
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        for pid in pids {
            guard let process = JobProcessReading.read(pid: pid), process.identity.isAlive else { continue }
            next[pid] = (process, now)
            var cpu: Double?
            if let (prior, time) = sessions[pid], prior.identity == process.identity,
               now > time, now - time <= 12_000_000_000 {
                cpu = cpuFraction(current: process.cpuTicks, previous: prior.cpuTicks, elapsed: Double(now - time))
            }
            readings[pid] = ProcessUsage(pid: pid, parentPID: process.parentPID, name: process.name,
                                         cpu: cpu, memoryBytes: process.memoryBytes, gpu: nil,
                                         applicationURL: process.applicationURL)
        }
        sessions = next
        return readings
    }

    /// Jobs without an attributable process group have an empty reading.
    /// Pass an empty list to drop the baselines when polling stops.
    public func sample(jobs: [ResourceJob]) -> [UUID: JobUsage] {
        let running = jobs.filter { $0.state == .running }
        let byGroup = Dictionary(grouping: running.filter { !$0.isReservation }) { $0.childGroup ?? 0 }
        let readings = byGroup.filter { $0.key > 1 && $0.value.count == 1 }
            .mapValues { JobProcessReading.groupMembers($0[0].childGroup ?? 0) }
        let pids = Set(readings.values.flatMap { $0.map(\.pid) })
        let gpuReadings = JobGPURegistry.sample(pids: pids)
        let sampledAt = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)

        var result: [UUID: JobUsage] = [:]
        var next: [UUID: JobSample] = [:]
        for job in running {
            guard !job.isReservation, let group = job.childGroup, let groupReadings = readings[group] else {
                result[job.id] = Self.unknown
                continue
            }
            let processes = groupReadings.filter { $0.stillBelongs(to: group) }.sorted { $0.pid < $1.pid }
            let prior = previous[job.id].flatMap { $0.group == group ? $0 : nil }
            guard !processes.isEmpty, isAttributable(job: job, group: group, processes: processes, prior: prior) else {
                result[job.id] = Self.unknown
                continue
            }

            let (elapsed, baseline) = interval(from: prior, to: sampledAt)
            var processSamples: [Int32: ProcessSample] = [:]
            let usage = processes.map { process in
                let old = baseline?.processes[process.pid].flatMap { $0.reading.identity == process.identity ? $0 : nil }
                let gpu = gpuReadings[process.pid]
                let gpuInterval = gpuInterval(current: gpu, previous: old?.gpu, elapsed: elapsed)
                processSamples[process.pid] = ProcessSample(reading: process, gpu: gpu, gpuInterval: gpuInterval)
                return ProcessUsage(pid: process.pid, parentPID: process.parentPID, name: process.name,
                                    cpu: cpuFraction(current: process.cpuTicks, previous: old?.reading.cpuTicks,
                                                     elapsed: elapsed),
                                    memoryBytes: process.memoryBytes, gpu: gpuInterval?.level(including: old?.gpuInterval),
                                    applicationURL: process.applicationURL)
            }
            let jobGPU = combinedGPU(current: processSamples, previous: baseline?.processes, elapsed: elapsed)
            let cpu = usage.compactMap(\.cpu)
            let memory = usage.compactMap(\.memoryBytes)
            result[job.id] = JobUsage(cpu: cpu.isEmpty ? nil : min(1, cpu.reduce(0, +)),
                                      memoryBytes: memory.count == usage.count ? memoryTotal(memory) : nil,
                                      gpu: jobGPU?.level(including: baseline?.gpuInterval), processes: usage)
            next[job.id] = JobSample(group: group, leader: processes.first { $0.pid == group }?.identity ?? prior?.leader,
                                    sampledAt: sampledAt, processes: processSamples, gpuInterval: jobGPU)
        }
        previous = next
        return result
    }

    private static let unknown = JobUsage(cpu: nil, memoryBytes: nil, gpu: nil, processes: [])

    private func isAttributable(job: ResourceJob, group: Int32, processes: [JobProcessReading], prior: JobSample?) -> Bool {
        if let leader = processes.first(where: { $0.pid == group }) {
            if let original = prior?.leader { return leader.identity == original }
            return leader.parentPID == job.owner.pid && job.owner.isAlive
        }
        // The group can outlive its leader. Keep sampling its surviving members
        // while the owner is alive or we can verify continuity from an earlier read.
        let observedContinuity = processes.contains { prior?.processes[$0.pid]?.reading.identity == $0.identity }
        return observedContinuity || job.owner.isAlive
    }

    private func interval(from prior: JobSample?, to now: UInt64) -> (Double, JobSample?) {
        guard let prior, now > prior.sampledAt, now - prior.sampledAt <= 12_000_000_000 else { return (0, nil) }
        return (Double(now - prior.sampledAt), prior)
    }

    private func cpuFraction(current: UInt64?, previous: UInt64?, elapsed: Double) -> Double? {
        guard elapsed > 0, let current, let previous, current >= previous else { return nil }
        return min(1, Double(current - previous) * nanosecondsPerTick / (elapsed * processorCount))
    }

    private func gpuInterval(current: GPUProcessReading?, previous: GPUProcessReading?, elapsed: Double) -> GPUInterval? {
        guard elapsed > 0, let previous, let change = current?.delta(from: previous) else { return nil }
        return GPUInterval(nanoseconds: change, elapsedNanoseconds: elapsed)
    }

    private func combinedGPU(current: [Int32: ProcessSample], previous: [Int32: ProcessSample]?, elapsed: Double) -> GPUInterval? {
        guard let previous else { return nil }
        let gpuPIDs = Set(current.filter { $0.value.gpu?.hasCounters == true }.keys)
            .union(previous.filter { $0.value.gpu?.hasCounters == true }.keys)
        guard !gpuPIDs.isEmpty else { return nil }
        var total: Double = 0
        for pid in gpuPIDs {
            guard let interval = current[pid]?.gpuInterval else { return nil }
            total += interval.nanoseconds
        }
        return GPUInterval(nanoseconds: total, elapsedNanoseconds: elapsed)
    }

    private func memoryTotal(_ values: [UInt64]) -> UInt64? {
        var total: UInt64 = 0
        for bytes in values {
            let (newTotal, overflow) = total.addingReportingOverflow(bytes)
            guard !overflow else { return nil }
            total = newTotal
        }
        return total
    }
}
