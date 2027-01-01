import Foundation
import ResourceCore

/// Only state changes and response delivery share a serial queue. Sampling and
/// waiting never block the stdin loop, including cancellation and status calls.
final class MCPWaits {
    private let queue: ResourceQueue
    let memory: MCPMemory
    private let owner: ProcessIdentity?
    private let state = DispatchQueue(label: "notchbot.mcp.waits")
    private let output = NSLock()
    private var pending: [AnyHashable: Wait] = [:]

    private final class Wait {
        let id: AnyHashable
        let job: UUID
        let deadline: DispatchTime
        init(_ id: AnyHashable, job: UUID, seconds: Int) {
            self.id = id
            self.job = job
            self.deadline = .now() + .seconds(seconds)
        }
    }

    init(queue: ResourceQueue, owner: ProcessIdentity?) {
        self.memory = MCPMemory(queue: queue)
        self.queue = queue
        self.owner = owner
    }

    @discardableResult
    func send(_ response: [String: Any]) -> Bool {
        output.lock()
        defer { output.unlock() }
        do {
            var bytes = try JSONSerialization.data(withJSONObject: response)
            bytes.append(10)
            try FileHandle.standardOutput.write(contentsOf: bytes)
            return true
        } catch { return false }
    }

    func isWaiting(_ job: UUID) -> Bool {
        state.sync { pending.values.contains { $0.job == job } }
    }

    func start(_ id: AnyHashable, job: UUID, seconds: Int) throws {
        try state.sync {
            let item = try queue.job(job)
            guard item.isReservation, item.owner == owner, pending[id] == nil,
                  !pending.values.contains(where: { $0.job == job }) else { throw QueueError.invalidState }
            let wait = Wait(id, job: job, seconds: seconds)
            pending[id] = wait
            sample(wait, after: .now())
        }
    }

    func cancel(_ id: AnyHashable) {
        state.sync {
            guard let wait = pending.removeValue(forKey: id), let owner else { return }
            try? queue.withdrawWaiting(owner: owner, id: wait.job)
        }
    }

    func disconnect() {
        state.sync {
            pending.removeAll()
            if let owner { try? queue.withdrawWaiting(owner: owner) }
        }
    }

    private func sample(_ wait: Wait, after time: DispatchTime) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: time) { [weak self] in
            guard let self else { return }
            autoreleasepool {
                if let owner = self.owner, let deferred = try? self.queue.deferredStatus(wait.job, owner: owner) {
                    self.state.async { self.respond(wait, reading: .deferred(deferred)) }
                } else {
                    let metrics = ResourceMetrics.sample()
                    self.state.async { autoreleasepool { self.respond(wait, reading: .sampled(metrics)) } }
                }
            }
        }
    }

    private enum Reading {
        case deferred(ReservationStatus)
        case sampled(ResourceMetrics)
    }

    private func respond(_ wait: Wait, reading: Reading) {
        guard pending[wait.id] === wait, let owner else { return }
        do {
            let wasWaiting: Bool
            let status: ReservationStatus
            switch reading {
            case .deferred(let pending):
                wasWaiting = true
                status = pending
            case .sampled(let metrics):
                wasWaiting = try queue.job(wait.job).state == .waiting
                status = try queue.pollReservation(wait.job, owner: owner, metrics: metrics)
            }
            if status.job.state == .waiting && DispatchTime.now() < wait.deadline {
                sample(wait, after: min(wait.deadline, .now() + .seconds(1)))
                return
            }
            pending[wait.id] = nil
            memory.granted(status)
            var value: [String: Any] = ["id": wait.job.uuidString, "granted": status.granted,
                                        "state": status.job.state.rawValue]
            if status.job.state == .waiting { value["timeout"] = true }
            value["admittedGiB"] = status.job.admittedGiB
            value["reason"] = status.reason
            value["priorityNotice"] = status.priorityNotice
            value["queuePosition"] = status.queuePosition
            let data = try JSONSerialization.data(withJSONObject: value)
            let result = ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]]]
            if !send(["jsonrpc": "2.0", "id": wait.id.base, "result": result]),
               wasWaiting, status.granted {
                // A failed pipe write means the caller never received this new grant.
                try? memory.release(wait.job, owner: owner, success: false)
            }
        } catch {
            pending[wait.id] = nil
            send(["jsonrpc": "2.0", "id": wait.id.base,
                  "result": ["isError": true, "content": [["type": "text", "text": error.localizedDescription]]]])
        }
    }
}
