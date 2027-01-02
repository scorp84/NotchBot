import Foundation
import ResourceCore

/// Samples run independently of poll_slot and of the dashboard. All access
/// to the transient process identities is serialized, including release.
final class MCPMemory {
    private let queue: ResourceQueue
    private let client = ProcessIdentity.identify(getppid())
    private let worker = DispatchQueue(label: "notchbot.mcp.memory", qos: .utility)
    private var trackers: [UUID: ReservationMemory] = [:]
    private var timer: DispatchSourceTimer?

    init(queue: ResourceQueue) { self.queue = queue }

    func granted(_ status: ReservationStatus) {
        guard status.granted, let client,
              let tracker = ReservationMemory(job: status.job, client: client) else { return }
        worker.sync {
            guard trackers[status.job.id] == nil else { return }
            trackers[status.job.id] = tracker
            guard timer == nil else { return }
            let source = DispatchSource.makeTimerSource(queue: worker)
            source.setEventHandler { [weak self] in self?.sample() }
            source.schedule(deadline: .now() + .milliseconds(500), repeating: .seconds(1))
            source.resume()
            timer = source
        }
    }

    func pin(_ id: UUID, pid: Int32) throws {
        try worker.sync {
            guard var tracker = trackers[id] else { throw QueueError.invalidState }
            let running = try queue.runningJobs()
            guard running.contains(where: { $0.id == id && !$0.cancelRequested }),
                  !running.contains(where: { $0.childGroup == pid }) else { throw QueueError.invalidState }
            try tracker.pin(pid: pid)
            trackers[id] = tracker
        }
    }

    private func sample() {
        guard let running = try? queue.runningJobs() else { return }
        for id in Array(trackers.keys) {
            trackers[id]?.sample(running: running, queue: queue)
        }
    }

    func release(_ id: UUID, owner: ProcessIdentity, success: Bool, report: ReservationPeak? = nil) throws {
        try worker.sync {
            try queue.releaseReservation(id, owner: owner, success: success,
                                         measurement: trackers[id]?.measurement ?? report,
                                         observation: trackers[id]?.observation)
            trackers[id] = nil
            if trackers.isEmpty { timer?.cancel(); timer = nil }
        }
    }

    deinit { timer?.cancel() }
}
