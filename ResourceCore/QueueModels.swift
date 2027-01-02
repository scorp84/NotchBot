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

    public var isDevice: Bool { self == .simulator || self == .emulator }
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
        !project.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !project.contains("/") &&
            !project.contains(where: { $0.isNewline }) &&
            (!isReservation || (project != "Native tools" && Self.toolFamilies.contains(workload ?? "")))
    }
    public static let taskNames = ["build", "test", "archive", "verify", "capture", "render", "install", "export", "benchmark"]
    public var task: String?
    public var deviceKey: String?
    public var buildKey: String?
    public var forecast: RAMBudget?
    public var observation: RunObservation?
    public var overlapped: Bool?
    public var suspended: Bool?
    public var endReason: String?
    public var waitHistory: WaitHistory?
    public var livePeakBytes: UInt64?
    var trial: DeviceTrial?
    var shadowPeer: ProfileKey?
    var shadowSource: UUID?
    var lastReading: Date?
    var usedShortBuild: Bool?
    public var observedDeviceOpportunity: Bool { shadowPeer != nil }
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
    var pressureBoundary: Date?
    // Loaded under queue.lock, encoded in its own file so older queue writers cannot erase it.
    var learning = LearningHistory()
    public internal(set) var learningUnavailable = false
    enum CodingKeys: String, CodingKey {
        case paused, jobs, pressureObserved, normalSince, cleanupOwner, pressureBoundary
    }
    public static let recoverySeconds: TimeInterval = 90
    static let soloWaitSeconds: TimeInterval = 30

    @discardableResult
    mutating func recordPressure(_ metrics: ResourceMetrics) -> Bool {
        let time = metrics.measuredAt
        let warning = metrics.memoryPressure == "warning" || metrics.memoryPressure == "critical"
        if warning {
            pressureObserved = true
            normalSince = nil
            pressureBoundary = max(pressureBoundary ?? time, time)
            for i in jobs.indices where jobs[i].state == .running {
                jobs[i].markStressed()
            }
            return true
        }
        guard !metrics.stale, time >= (pressureBoundary ?? .distantPast) else { return false }
        if pressureObserved == true {
            guard metrics.memoryPressure == "normal" else {
                normalSince = nil
                pressureBoundary = time
                return true
            }
            if let start = normalSince {
                if time.timeIntervalSince(start) >= Self.recoverySeconds {
                    pressureObserved = nil
                    normalSince = nil
                    pressureBoundary = time
                }
            } else {
                normalSince = time
                pressureBoundary = time
            }
        }
        return true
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
        if metrics.stale || metrics.measuredAt < (pressureBoundary ?? .distantPast) { return "Refreshing stale measurements" }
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
                  let blocking = capacityBlock(for: first, metrics: metrics),
                  blocking != Self.stabilizing,
                  (running.count == 1 && running[0].kind.peak) ||
                    (running.isEmpty && metrics.measuredAt.timeIntervalSince(first.submittedAt) < Self.soloWaitSeconds) ||
                    canFitShortBuild(job, before: first, blockedBy: blocking, metrics: metrics)
            else { return "Waiting for earlier job" }
        }
        return capacityBlock(for: job, metrics: metrics)
    }

    // One small, measured build may fill an otherwise idle slot behind an
    // externally blocked head. A ready head and manual order always win.
    private func canFitShortBuild(_ job: ResourceJob, before first: ResourceJob,
                                  blockedBy reason: String, metrics: ResourceMetrics) -> Bool {
        guard first.usedShortBuild != true, metrics.thermal == "nominal", metrics.cpuLoad <= 0.4,
              !learningUnavailable, job.workload != "other", job.workload != nil,
              reason == "GPU load is high" || reason.hasPrefix("Unmanaged workload:") ||
                reason == "Waiting for CPU and GPU headroom",
              job.buildKey == nil || job.buildKey != first.buildKey else { return false }
        let profile = budget(for: job, at: metrics.measuredAt)
        return profile.reliableRuns >= 3 && !profile.cautious && profile.gib <= 8 &&
               (profile.cpu ?? 1) <= 0.25 && (profile.gpu ?? 0) <= 0.05 &&
               (profile.duration ?? .infinity) <= 30
    }

    private func capacityBlock(for job: ResourceJob, metrics: ResourceMetrics) -> String? {
        let active = running
        if let space = metrics.diskFreeBytes, space < 25_000_000_000 {
            return "Less than 25 GB free on the home volume · review Cleanup"
        }
        if metrics.thermal == "serious" || metrics.thermal == "critical" { return "Mac needs to cool down" }
        let peakActive = active.contains { $0.kind.peak }
        let devicePair = active.count == 1 && active[0].kind.isDevice && job.kind.isDevice
        if peakActive && job.kind.peak && !devicePair { return Self.peakBusyReason }
        if devicePair && !job.independent(of: active[0]) {
            return "Device jobs need distinct device and build locks"
        }
        if metrics.cpuLoad > 0.8 { return "CPU load is high" }
        if job.kind.gpuIntensive, let gpu = metrics.gpuLoad, gpu > 0.85 { return "GPU load is high" }
        if job.kind.peak, let external = unmanagedWorkloads(metrics: metrics).first {
            return "Unmanaged workload: \(external.name)"
        }
        if active.count >= 2 { return "Both slots occupied" }
        let forecast = budget(for: job, at: metrics.measuredAt)
        let fairOverlap = metrics.thermal == "fair" && !active.isEmpty
        if let other = active.first {
            if other.cancelRequested || !other.owner.isAlive { return "Waiting for previous job to finish" }
            if other.suspended == true { return "Previous job suspended · review Queue" }
            if let key = job.buildKey, key.lowercased() == other.buildKey?.lowercased() { return "Build root in use" }
            if other.observation?.stressed == true || forecast.cautious || other.forecast?.cautious == true || learningUnavailable {
                return "Solo run after resource stress or missing history"
            }
            // A device can spend minutes collecting diagnostics. At fair
            // temperature only a modest build may use the otherwise idle slot.
            if metrics.thermal != "nominal" {
                guard fairOverlap, job.kind == .build, other.kind.peak, forecast.gib <= 8,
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
            let runningForecast = other.forecast ?? budget(for: other, at: metrics.measuredAt)
            if let cpu = forecast.cpu, max(metrics.cpuLoad, runningForecast.cpu ?? 0) + cpu > 0.90 {
                return "Predicted CPU load is high"
            }
            if let gpu = forecast.gpu, max(metrics.gpuLoad ?? 0, runningForecast.gpu ?? 0) + gpu > 0.85 {
                return "Predicted GPU load is high"
            }
            if devicePair, let reason = deviceBlock(job, other, forecast, runningForecast, metrics) { return reason }
        }
        // Advisory working-set budget; macOS owns actual RAM allocation.
        let physicalGiB = Int(metrics.memoryBytes / 1_073_741_824)
        let reserved = active.reduce(0) { sum, job in
            let observed = Int(ceil(Double(job.livePeakBytes ?? 0) * 1.25 / 1_073_741_824))
            return sum + max(observed, job.admittedGiB ?? budget(for: job, at: metrics.measuredAt).gib)
        }
        // Only a solo start may relax an estimate. Never truncate a parallel reservation.
        let estimate = active.isEmpty ? min(forecast.gib, max(1, physicalGiB / 2)) : forecast.gib
        let capacity = max(1, physicalGiB - max(4, physicalGiB / 4))
        if !active.isEmpty && (reserved > capacity || estimate > capacity - reserved) {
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
        return devicePair ? deviceTrialBlock(job, active[0], metrics) : nil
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
