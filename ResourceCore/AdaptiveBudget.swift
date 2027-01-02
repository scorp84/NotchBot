import Foundation

public enum PeakSource: String, Codable { case observed, reported }

/// All load fractions refer to this Mac. Host GPU is deliberately distinct from attributed GPU.
public struct RunObservation: Codable, Equatable {
    public internal(set) var samples = 0
    public internal(set) var incomplete = false
    public internal(set) var cpu: Double?
    public internal(set) var gpu: Double?
    public internal(set) var hostGPU: Double?
    public internal(set) var stressed = false
    public internal(set) var swapGrowth: UInt64 = 0
    public init() {}
}

public struct RAMBudget: Codable, Equatable {
    public let gib: Int
    public let runs: Int
    public let reliableRuns: Int
    public let cpu: Double?
    public let gpu: Double?
    public let duration: TimeInterval?
    let hostGPU: Double?
    let cautious: Bool
    let floor: Bool
    public var label: String {
        if cautious { return "\(gib) GiB · caution" }
        if runs == 0 { return "\(gib) GiB · \(floor ? "default" : "guarded")" }
        let count = runs == 1 ? "1 run" : "\(runs) runs"
        if floor { return "\(gib) GiB floor · \(count)" }
        return "\(gib) GiB · \(reliableRuns >= 3 ? "learned" : "guarded") · \(count)"
    }
}

struct ProfileKey: Hashable, Codable {
    let project: String
    let kind: JobClass
    let tool: String
    let task: String?

    init(_ job: ResourceJob) {
        project = job.project
        kind = job.kind
        tool = job.workload ?? "other"
        task = job.task
    }
}

/// Keep only the measurements needed for prediction. Never archive commands, PIDs or device IDs.
struct LearningRun: Codable, Equatable {
    let id: UUID
    let end: Date
    let bytes: UInt64?
    let seconds: Double?
    let source: PeakSource?
    let native: Bool
    let observation: RunObservation?
    let stressed: Bool
    let parallel: Bool
    let shadowPeer: ProfileKey?
    let forecastMiss: Bool

    init?(_ j: ResourceJob) {
        guard j.hasProfile, j.state.terminal else { return nil }
        let success = j.state == .completed && !j.cancelRequested
        let risk = j.observation?.stressed == true || (j.overlapped == true && !success)
        let measured = (j.peakBytes ?? 0) > 0 && (!j.isReservation || j.peakSource != nil)
        guard risk || (success && measured) else { return nil }
        id = j.id
        end = j.finishedAt ?? j.submittedAt
        bytes = measured && (success || j.observation?.stressed == true) ? j.peakBytes : nil
        seconds = success ? j.startedAt.map { (j.finishedAt ?? j.submittedAt).timeIntervalSince($0) } : nil
        source = j.peakSource
        native = j.isReservation
        observation = j.observation
        parallel = j.overlapped == true
        let slow = parallel && (seconds ?? 0) > max(60, (j.forecast?.duration ?? .infinity) * 2)
        stressed = risk || slow
        shadowPeer = success && !stressed && !parallel ? j.shadowPeer : nil
        forecastMiss = j.admittedGiB.map { Double(j.peakBytes ?? 0) > Double($0) * 1_073_741_824 } ?? false
    }

    var trusted: Bool {
        guard bytes != nil, source != .reported, !stressed, let observation else { return false }
        return !observation.incomplete && observation.samples >= 3
    }
}

/// Independent source windows prevent a flood of reports from displacing local observations.
struct LearningHistory: Codable, Equatable {
    var profiles: [ProfileKey: [LearningRun]] = [:]

    mutating func absorb(_ jobs: [ResourceJob]) {
        var changed = Set<ProfileKey>()
        for job in jobs {
            guard let run = LearningRun(job) else { continue }
            let key = ProfileKey(job)
            guard profiles[key]?.contains(where: { $0.id == run.id }) != true else { continue }
            profiles[key, default: []].append(run)
            changed.insert(key)
        }
        for key in changed { profiles[key] = Self.recent(profiles[key]!) }
        if profiles.count > 128 {
            let oldest = profiles.sorted { ($0.value.first?.end ?? .distantPast) < ($1.value.first?.end ?? .distantPast) }
            for item in oldest.prefix(profiles.count - 128) { profiles.removeValue(forKey: item.key) }
        }
    }

    static func recent(_ entries: [LearningRun]) -> [LearningRun] {
        var commands = 0, observed = 0, reported = 0, partial = 0, problems = 0
        return entries.sorted { $0.end > $1.end }.filter { run in
            if run.stressed { problems += 1; return problems <= 4 }
            if run.source == .reported { reported += 1; return reported <= 8 }
            if !run.trusted { partial += 1; return partial <= 12 }
            if run.native { observed += 1; return observed <= 16 }
            commands += 1
            return commands <= 16
        }
    }
}

extension QueueState {
    func runs(for job: ResourceJob) -> [LearningRun] {
        let key = ProfileKey(job)
        let saved = learning.profiles[key] ?? []
        var ids = Set(saved.map(\.id))
        let new = jobs.compactMap { candidate -> LearningRun? in
            guard candidate.state.terminal, ProfileKey(candidate) == key,
                  ids.insert(candidate.id).inserted else { return nil }
            return LearningRun(candidate)
        }
        return new.isEmpty ? saved : LearningHistory.recent(saved + new)
    }

    public func budget(for job: ResourceJob, at now: Date = Date()) -> RAMBudget {
        let baseline = job.kind.estimatedRAMGiB
        let history = job.hasProfile ? runs(for: job) : []
        let recent = history.filter { now.timeIntervalSince($0.end) <= 30 * 86_400 }
        let measured = recent.filter { $0.bytes != nil && !$0.stressed }
        let local = measured.filter { $0.source != .reported }
        let reliable = local.filter { $0.trusted && (job.isReservation || !$0.native) }
        let cautious = recent.filter { $0.stressed || $0.trusted }.prefix(3).contains(where: \.stressed)
        let serviceBacked = ["gradle", "gradlew", "xcodebuild"].contains(job.workload ?? "")
        let tinyLauncher = serviceBacked && reliable.prefix(3).contains { ($0.bytes ?? 0) < 1 << 30 }
        let guarded = job.kind.isDevice || job.workload == "other" || job.workload == nil ||
            reliable.count < 3 || tinyLauncher || cautious || learningUnavailable
        var estimate = guarded ? baseline : baseline / 2
        if job.task != nil, reliable.count < 3 {
            // New task labels must not erase a large estimate from a pre-upgrade, unlabelled job.
            var generic = job
            generic.task = nil
            estimate = max(estimate, budget(for: generic, at: now).gib)
        }
        // New peaks protect immediately. Only subsequent measurements of the same
        // quality can retire a high peak. Older data loses weight over weeks.
        var counters = [Int](repeating: 0, count: 4)
        for run in history {
            guard let bytes = run.bytes else { continue }
            let bucket = run.stressed ? 3 : run.source == .reported ? 2 : run.native ? 1 : 0
            let age = max(0, now.timeIntervalSince(run.end) / 86_400 - 7)
            let steps = max(0, counters[bucket] - 2)
            let weight = pow(0.88, Double(steps)) * pow(0.5, age / 21)
            let padded = Double(bytes) / 1_073_741_824 * 1.25
            estimate = max(estimate, Int(ceil(padded * weight)))
            if run.trusted || bucket >= 2 { counters[bucket] += 1 }
            if run.trusted {
                counters[2] += 1
                counters[3] += 1
            }
        }
        // Keep a safety margin following repeated misses or a pressure/thermal incident.
        if cautious || local.prefix(4).filter(\.forecastMiss).count >= 2 {
            estimate += max(1, (estimate + 7) / 8)
        }
        func prediction(_ value: (LearningRun) -> Double?) -> Double? {
            let values = reliable.compactMap(value).filter { $0.isFinite && $0 >= 0 }.prefix(12)
            guard values.count >= 3 else { return nil }
            var sum = 0.0, weights = 0.0
            for (i, v) in values.enumerated() {
                let w = pow(0.8, Double(i))
                sum += v * w
                weights += w
            }
            return sum / weights
        }
        return RAMBudget(gib: estimate, runs: min(10, measured.count), reliableRuns: reliable.count,
                         cpu: prediction { $0.observation?.cpu }, gpu: prediction { $0.observation?.gpu },
                         duration: prediction { $0.seconds }, hostGPU: prediction { $0.observation?.hostGPU },
                         cautious: cautious, floor: guarded && estimate == baseline)
    }
}
