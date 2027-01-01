import Foundation
import Darwin

public enum QueueError: LocalizedError {
    case io(String), missing, invalidState, orderChanged
    public var errorDescription: String? {
        switch self {
        case .io(let message): return message
        case .missing: return "Job not found"
        case .invalidState: return "Job is not in the required state"
        case .orderChanged: return "Waiting jobs changed. Check the current order and try again."
        }
    }
}

/// All clients (CLI, MCP, UI) share one durable, locally locked queue.
/// Never hold the lock while executing a process or sampling host resources.
public final class ResourceQueue {
    public let directory: URL
    private var stateURL: URL { directory.appendingPathComponent("queue.json") }
    private var lockURL: URL { directory.appendingPathComponent("queue.lock") }

    public init(directory: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".notchbot/resources", isDirectory: true)) {
        self.directory = directory
    }

    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let fd = open(lockURL.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw QueueError.io("Cannot open resource queue lock") }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw QueueError.io("Cannot lock resource queue") }
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }

    private func readState() throws -> QueueState {
        guard FileManager.default.fileExists(atPath: stateURL.path) else { return QueueState() }
        return try JSONDecoder().decode(QueueState.self, from: Data(contentsOf: stateURL))
    }

    /// Keep the final idle check and the atomic app swap indivisible with respect to job submissions.
    /// No process launches, network calls or other queue operations inside the closure.
    public func performIfIdle(_ swap: () throws -> Void) throws -> Bool {
        try withLock {
            let state = try readState()
            guard !state.paused, state.cleanupOwner?.isAlive != true, state.jobs.allSatisfy({ $0.state.terminal }) else { return false }
            try swap()
            return true
        }
    }

    private func transaction<T>(_ body: (inout QueueState) throws -> T) throws -> T {
        try withLock {
            var state = try readState()
            let before = state
            reconcile(&state)
            let result = try body(&state)
            let terminal = state.jobs.filter { $0.state.terminal }
            if terminal.count > 100 {
                let removed = Set(terminal.sorted { ($0.finishedAt ?? .distantPast) < ($1.finishedAt ?? .distantPast) }
                    .prefix(terminal.count - 100).map(\.id))
                state.jobs.removeAll { removed.contains($0.id) }
            }
            if state != before {
                let data = try JSONEncoder().encode(state)
                try data.write(to: stateURL, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateURL.path)
            }
            return result
        }
    }

    private func reconcile(_ state: inout QueueState) {
        if state.cleanupOwner?.isAlive == false { state.cleanupOwner = nil }
        for i in state.jobs.indices where !state.jobs[i].state.terminal && !state.jobs[i].owner.isAlive {
            // Cooperative reservations may own work outside our process group.
            // Never assume native tools stopped when their MCP client disconnects.
            if state.jobs[i].isReservation && state.jobs[i].state == .running { continue }
            // Do not admit replacement jobs while an orphaned child group is still executing.
            if let group = state.jobs[i].childGroup, ProcessIdentity.groupAlive(group) { continue }
            // A short recovery window covers owner death during spawn.
            if let started = state.jobs[i].startedAt, Date().timeIntervalSince(started) < 10 { continue }
            state.jobs[i].state = .interrupted
            state.jobs[i].finishedAt = Date()
        }
    }

    /// Read only the queue, without collecting system-wide CPU/GPU metrics.
    public func runningJobs() throws -> [ResourceJob] {
        try withLock { try readState().running }
    }

    /// Device inventory needs the job list, without a second system scan.
    public func currentState() throws -> QueueState {
        try withLock { try readState() }
    }

    /// Cheap negative check for polling clients. Never grant from this read.
    /// The head still samples pressure, and a build may use a spare slot.
    public func deferredStatus(_ id: UUID, owner: ProcessIdentity) throws -> ReservationStatus? {
        try withLock {
            let state = try readState()
            let line = state.waiting
            guard let index = line.firstIndex(where: { $0.id == id }),
                  line[index].owner == owner else { return nil }
            let job = line[index]
            if !state.paused {
                guard index > 0 else { return nil }
                // A stale head must go through reconciliation, even when
                // no other host or dashboard is watching the queue.
                guard line.first?.owner.isAlive == true else { return nil }
                if job.kind == .build && line.first?.kind.peak == true &&
                    line.first(where: { $0.kind == .build })?.id == id { return nil }
            }
            return .init(job: job, granted: false,
                         reason: state.paused ? "Queue paused" : "Waiting for earlier job",
                         queuePosition: index + 1)
        }
    }

    public func snapshot() throws -> QueueSnapshot {
        let metrics = ResourceMetrics.sample()
        return try transaction {
            $0.recordPressure(metrics)
            return .init(queue: $0, metrics: metrics)
        }
    }

    /// Serialize a confirmed device shutdown with grants. Never hold the file
    /// lock across a subprocess. A crashed owner is cleared by reconcile().
    public func withDeviceCleanup(kind: JobClass, _ body: () throws -> Void) throws {
        guard kind == .simulator || kind == .emulator,
              let owner = ProcessIdentity.identify(getpid()) else { throw QueueError.invalidState }
        try transaction { state in
            guard state.cleanupOwner == nil, state.running.isEmpty,
                  !state.waiting.contains(where: { $0.kind == kind }) else {
                throw QueueError.io("Work is active or queued for this device. Try again later.")
            }
            state.cleanupOwner = owner
        }
        defer {
            try? transaction { state in
                if state.cleanupOwner == owner { state.cleanupOwner = nil }
            }
        }
        try body()
    }
    @discardableResult
    public func submit(_ job: ResourceJob) throws -> Int {
        try transaction { state in
            state.jobs.append(job)
            return state.waiting.count
        }
    }
    public func job(_ id: UUID) throws -> ResourceJob {
        try transaction {
            guard let job = $0.jobs.first(where: { $0.id == id }) else { throw QueueError.missing }
            return job
        }
    }

    public func claim(_ id: UUID, owner: ProcessIdentity, metrics: ResourceMetrics) throws -> String? {
        try claimCommand(id, owner: owner, metrics: metrics).reason
    }

    public func claimCommand(_ id: UUID, owner: ProcessIdentity, metrics: ResourceMetrics) throws -> ReservationStatus {
        try admit(id, owner: owner, metrics: metrics, reservation: false)
    }

    public func attachChild(_ id: UUID, owner: ProcessIdentity, group: Int32) throws {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].owner == owner, state.jobs[i].state == .running else { throw QueueError.invalidState }
            state.jobs[i].childGroup = group
        }
    }
    public func finish(_ id: UUID, owner: ProcessIdentity, code: Int32, cancelled: Bool, peakBytes: UInt64? = nil) throws {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].owner == owner, !state.jobs[i].state.terminal else { return }
            state.jobs[i].peakBytes = peakBytes
            state.jobs[i].exitCode = code
            state.jobs[i].state = cancelled ? .cancelled : (code == 0 ? .completed : .failed)
            state.jobs[i].finishedAt = Date()
        }
    }
    public func setPaused(_ value: Bool) throws { try transaction { $0.paused = value } }
    public func cancel(_ id: UUID, expectedState: JobState? = nil) throws {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }) else { throw QueueError.missing }
            if let expectedState, state.jobs[i].state != expectedState { throw QueueError.invalidState }
            guard !state.jobs[i].state.terminal else { return }
            state.jobs[i].cancelRequested = true
            if state.jobs[i].state == .waiting {
                state.jobs[i].state = .cancelled
                state.jobs[i].finishedAt = Date()
            }
        }
    }


    /// A disconnected client cannot use a pending request. Never revoke a grant
    /// that might still protect a running native tool.
    public func withdrawWaiting(owner: ProcessIdentity, id: UUID? = nil) throws {
        try transaction { state in
            for i in state.jobs.indices {
                let job = state.jobs[i]
                guard job.owner == owner, job.isReservation, job.state == .waiting,
                      id == nil || job.id == id else { continue }
                state.jobs[i].state = .cancelled
                state.jobs[i].finishedAt = Date()
            }
        }
    }

    public func pollReservation(_ id: UUID, owner: ProcessIdentity, metrics: ResourceMetrics) throws -> ReservationStatus {
        try admit(id, owner: owner, metrics: metrics, reservation: true)
    }

    /// The status and grant come from one locked transaction for both CLI and MCP.
    private func admit(_ id: UUID, owner: ProcessIdentity, metrics: ResourceMetrics,
                       reservation: Bool) throws -> ReservationStatus {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].owner == owner, state.jobs[i].isReservation == reservation,
                  reservation || state.jobs[i].state == .waiting else { throw QueueError.invalidState }
            state.recordPressure(metrics)
            if state.jobs[i].state == .waiting {
                if let reason = state.blockReason(for: id, metrics: metrics) {
                    return .init(job: state.jobs[i], granted: false, reason: reason,
                                 queuePosition: state.waiting.firstIndex { $0.id == id }.map { $0 + 1 })
                }
                let estimate = state.budget(for: state.jobs[i])
                state.jobs[i].admittedGiB = estimate.gib
                state.jobs[i].state = .running
                state.jobs[i].startedAt = Date()
            }
            let job = state.jobs[i]
            return .init(job: job, granted: job.state == .running && !job.cancelRequested,
                         reason: job.cancelRequested ? "Stop requested by user; finish or stop your tool, then release the slot" : nil)
        }
    }

    public func releaseReservation(_ id: UUID, owner: ProcessIdentity, success: Bool,
                                   measurement: ReservationPeak? = nil) throws {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].owner == owner, state.jobs[i].isReservation else { throw QueueError.invalidState }
            guard !state.jobs[i].state.terminal else { return }
            let job = state.jobs[i]
            if job.state == .running, success, !job.cancelRequested, job.hasProfile,
               let measurement, let start = job.startedAt, Date().timeIntervalSince(start) >= 2 {
                state.jobs[i].peakBytes = measurement.bytes
                state.jobs[i].peakSource = measurement.source
            }
            state.jobs[i].state = job.state == .waiting || job.cancelRequested ? .cancelled : (success ? .completed : .failed)
            state.jobs[i].finishedAt = Date()
        }
    }

    /// Manual recovery only; a disconnected reservation must not be released
    /// automatically because an unmanaged native tool could still be active.
    public func releaseOrphanedReservation(_ id: UUID) throws {
        try transaction { state in
            guard let i = state.jobs.firstIndex(where: { $0.id == id }),
                  state.jobs[i].isReservation, state.jobs[i].state == .running,
                  !state.jobs[i].owner.isAlive else { throw QueueError.invalidState }
            state.jobs[i].state = .interrupted
            state.jobs[i].finishedAt = Date()
        }
    }

    /// UI moves (including undo) apply to the waiting list the user actually saw.
    /// Check it under the same lock as the write, after reconciling dead owners.
    public func move(_ id: UUID, to target: Int, expectedOrder: [UUID]? = nil) throws {
        try transaction { state in
            let indices = state.jobs.indices.filter { state.jobs[$0].state == .waiting }
            var waiting = indices.map { state.jobs[$0] }
            if let expectedOrder, expectedOrder != waiting.map(\.id) { throw QueueError.orderChanged }
            guard let i = waiting.firstIndex(where: { $0.id == id }) else { throw QueueError.invalidState }
            let job = waiting.remove(at: i)
            waiting.insert(job, at: min(max(target, 0), waiting.count))
            let positions = Dictionary(uniqueKeysWithValues: indices.enumerated().map { (state.jobs[$0.element].id, $0.offset) })
            let now = Date()
            for (position, index) in indices.enumerated() {
                var item = waiting[position]
                if let before = positions[item.id], before != position {
                    item.priorityChange = PriorityChange(fromPosition: before + 1, toPosition: position + 1, changedAt: now)
                }
                state.jobs[index] = item
            }
        }
    }
}
