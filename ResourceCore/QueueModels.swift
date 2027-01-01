import Foundation

public enum JobClass: String, Codable, CaseIterable {
    case build, simulator, emulator, render, heavy

    public var estimatedRAMGiB: Int {
        switch self {
        case .build: return 8
        case .simulator: return 12
        case .emulator: return 16
        case .render: return 24
        case .heavy: return 16
        }
    }

    public var peak: Bool { self != .build }
    public var gpuIntensive: Bool { self == .render || self == .emulator || self == .simulator || self == .heavy }
}

public enum JobMode: String, Codable { case managedCommand, reservation }

public enum JobState: String, Codable {
    case waiting, running, completed, failed, cancelled, interrupted
    public var terminal: Bool { self != .waiting && self != .running }
}

/// Last manual reorder affecting this job. Positions are one-based at move time.
/// Keep this on the job so an immediate grant cannot swallow a priority update.
public struct PriorityChange: Codable, Equatable {
    public var fromPosition: Int
    public var toPosition: Int
    public var changedAt: Date
    public var message: String {
        "Manual priority change: #\(fromPosition) → #\(toPosition)"
    }
}

public struct ResourceJob: Codable, Identifiable, Equatable {
    public var id = UUID()
    public var title: String
    public var agent: String
    public var project: String
    public var kind: JobClass
    public var mode: JobMode?
    public var isReservation: Bool { mode == .reservation }
    public var state: JobState = .waiting
    public var submittedAt = Date()
    public var priorityChange: PriorityChange?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var owner: ProcessIdentity
    public var childGroup: Int32?
    /// Optional for older clients and commands without an enclosing .app.
    public var applicationBundleID: String?
    public var cancelRequested = false
    public var workload: String?
    public static let toolFamilies = ["xcodebuild", "swift", "gradlew", "gradle", "blender", "ffmpeg", "emulator", "simulator"]
    public var hasProfile: Bool {
        !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            (!isReservation || (project != "Native tools" && Self.toolFamilies.contains(workload ?? "")))
    }
    public var peakSource: PeakSource?
    public var peakBytes: UInt64?
    public var admittedGiB: Int?
    public var exitCode: Int32?

    public init(title: String, agent: String, project: String, kind: JobClass, owner: ProcessIdentity, mode: JobMode = .managedCommand) {
        self.title = String(title.prefix(140))
        self.agent = String(agent.prefix(60))
        self.project = String(project.prefix(100))
        self.kind = kind
        self.owner = owner
        self.mode = mode
    }
}

public struct QueueState: Codable, Equatable {
    public static let peakBusyReason = "Another render, device test or heavy job is active"
    public var paused = false
    public var jobs: [ResourceJob] = []
    // Optional for queues written before recovery tracking was introduced.
    var pressureObserved: Bool?
    var normalSince: Date?
    var cleanupOwner: ProcessIdentity?
    public static let recoverySeconds: TimeInterval = 90
    static let soloWaitSeconds: TimeInterval = 30

    mutating func recordPressure(_ metrics: ResourceMetrics) {
        if metrics.memoryPressure == "warning" || metrics.memoryPressure == "critical" {
            pressureObserved = true
            normalSince = nil
        } else if pressureObserved == true {
            guard metrics.memoryPressure == "normal" else { normalSince = nil; return }
            if let start = normalSince, metrics.measuredAt >= start {
                if metrics.measuredAt.timeIntervalSince(start) >= Self.recoverySeconds {
                    pressureObserved = nil
                    normalSince = nil
                }
            } else {
                normalSince = metrics.measuredAt
            }
        }
    }

    public init() {}

    public var running: [ResourceJob] { jobs.filter { $0.state == .running } }
    public var waiting: [ResourceJob] { jobs.filter { $0.state == .waiting } }

    public func unmanagedWorkloads(metrics: ResourceMetrics) -> [ObservedWorkload] {
        let managedGroups = Set(running.compactMap(\.childGroup))
        return metrics.observedHeavy.filter { !managedGroups.contains($0.group) }
    }

    public func blockReason(for id: UUID, metrics: ResourceMetrics) -> String? {
        guard let job = waiting.first(where: { $0.id == id }) else { return "Job no longer waiting" }
        if paused { return "Queue paused" }
        if metrics.memoryPressure != "normal" { return "Memory pressure: \(metrics.memoryPressure)" }
        if pressureObserved == true { return "Waiting for 90 s of normal memory pressure" }
        if cleanupOwner != nil { return "Finishing device shutdown" }
        // Keep the first build eligible while a running peak already prevents
        // the next peak from starting. Without a running peak, bound bypass
        // time so a blocked head cannot be starved by consecutive builds.
        if let first = waiting.first, first.id != id {
            guard job.kind == .build, waiting.first(where: { $0.kind == .build })?.id == id,
                  waiting.prefix(while: { $0.id != id }).allSatisfy({ $0.priorityChange == nil }),
                  job.priorityChange == nil,
                  first.kind.peak,
                  (running.count == 1 && running[0].kind.peak) ||
                    (running.isEmpty && metrics.measuredAt.timeIntervalSince(first.submittedAt) < Self.soloWaitSeconds),
                  capacityBlock(for: first, metrics: metrics) != nil
            else { return "Waiting for earlier job" }
        }
        return capacityBlock(for: job, metrics: metrics)
    }

    private func capacityBlock(for job: ResourceJob, metrics: ResourceMetrics) -> String? {
        let active = running
        if let space = metrics.diskFreeBytes, space < 25_000_000_000 {
            return "Less than 25 GB free on the home volume · review Cleanup"
        }
        if metrics.thermal == "serious" || metrics.thermal == "critical" { return "Mac needs to cool down" }
        let peakActive = active.contains { $0.kind.peak }
        if peakActive && job.kind.peak { return Self.peakBusyReason }
        if metrics.cpuLoad > 0.8 { return "CPU load is high" }
        if job.kind.gpuIntensive, let gpu = metrics.gpuLoad, gpu > 0.85 { return "GPU load is high" }
        if job.kind.peak, let external = unmanagedWorkloads(metrics: metrics).first {
            return "Unmanaged workload: \(external.name)"
        }
        if active.count >= 2 { return "Both slots occupied" }
        let fairOverlap = metrics.thermal == "fair" && !active.isEmpty
        if let other = active.first {
            if other.cancelRequested || !other.owner.isAlive { return "Waiting for previous job to finish" }
            // A device can spend minutes collecting diagnostics. At fair
            // temperature only a modest build may use the otherwise idle slot.
            if metrics.thermal != "nominal" {
                guard fairOverlap, job.kind == .build, other.kind.peak, budget(for: job).gib <= 8,
                      let start = other.startedAt, metrics.measuredAt.timeIntervalSince(start) >= 60,
                      metrics.cpuLoad <= 0.30, let gpu = metrics.gpuLoad, gpu <= 0.35
                else { return "Waiting for nominal temperature" }
            }
            // Avoid two claims on the same idle sample before the first job ramps up.
            let mixed = peakActive || job.kind.peak
            guard let start = other.startedAt,
                  metrics.measuredAt.timeIntervalSince(start) >= (mixed ? 6 : 2)
            else { return "Measuring load after job start" }
            if mixed {
                if other.kind == .heavy || job.kind == .heavy { return "Unspecified heavy workload" }
                guard let gpu = metrics.gpuLoad, gpu <= 0.50, metrics.cpuLoad <= 0.40
                else { return "Waiting for CPU and GPU headroom" }
            } else if metrics.cpuLoad > 0.65 { return "Waiting for CPU headroom" }
        }
        // Advisory working-set budget; macOS owns actual RAM allocation.
        let physicalGiB = Int(metrics.memoryBytes / 1_073_741_824)
        let reserved = active.reduce(0) { $0 + min($1.admittedGiB ?? budget(for: $1).gib, max(1, physicalGiB / 2)) }
        let estimate = min(budget(for: job).gib, max(1, physicalGiB / 2))
        if reserved + estimate > max(1, physicalGiB - max(4, physicalGiB / 4)) {
            return "Insufficient estimated RAM budget"
        }
        // Running jobs are already reflected in VM statistics. Allow for further
        // growth and keep a separate system reserve. Cache is only an estimate.
        guard let bytes = metrics.reclaimableBytes else { return "Memory headroom unknown" }
        let reserve = max(2, min(8, physicalGiB / 8))
        let floor = reserve + (estimate + reserved + 1) / 2 + (fairOverlap ? 2 : 0)
        if bytes < UInt64(floor) * 1_073_741_824 {
            // The cache estimate is a target, not a precondition for progress.
            // Count time already spent in the queue. Only the head can start
            // below target, and any subsequent overlap must pass the full test.
            if active.isEmpty && waiting.first?.id == job.id {
                if metrics.measuredAt.timeIntervalSince(job.submittedAt) >= Self.soloWaitSeconds {
                    return nil
                }
                return "RAM target ~\(floor) GiB · solo start eligible after \(Int(Self.soloWaitSeconds)) s queued"
            }
            return "Waiting for ~\(floor) GiB for parallel work"
        }
        return nil
    }
}

public struct ReservationStatus: Codable {
    public var job: ResourceJob
    public var granted: Bool
    public var reason: String?
    public var queuePosition: Int?
    public var priorityNotice: String?
    public init(job: ResourceJob, granted: Bool, reason: String?, queuePosition: Int? = nil) {
        self.queuePosition = queuePosition
        self.priorityNotice = job.priorityChange?.message
        self.job = job; self.granted = granted; self.reason = reason
    }
}

public struct QueueSnapshot: Codable {
    public var queue: QueueState
    public var metrics: ResourceMetrics

    public init(queue: QueueState, metrics: ResourceMetrics) {
        self.queue = queue
        self.metrics = metrics
    }
}
