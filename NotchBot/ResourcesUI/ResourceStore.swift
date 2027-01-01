import SwiftUI
import ResourceCore

/// One sampler for both windows. Keep process enumeration, IOKit and queue
/// locking off the main thread. The CLI collects its own measurements for admission.
private actor QueueReader {
    private let queue: ResourceQueue
    private var sampler = JobSampler()

    init(queue: ResourceQueue) { self.queue = queue }

    func read(pids: Set<Int32>) throws -> (QueueSnapshot, [UUID: JobUsage], [Int32: ProcessUsage]) {
        let snapshot = try queue.snapshot()
        let jobs = snapshot.queue.running
        let usage = sampler.sample(jobs: jobs)
        return (snapshot, usage, sampler.sampleSessions(pids: pids))
    }

    func apply(_ action: @Sendable (ResourceQueue) throws -> Void) throws {
        try action(queue)
    }
}

@MainActor
final class ResourceStore: ObservableObject {
    private let reader: QueueReader
    let runtimes: RuntimeStore
    private weak var agents: AgentStore?
    @Published private(set) var sessionUsage: [String: ProcessUsage] = [:]
    @Published private(set) var snapshot: QueueSnapshot?
    @Published private(set) var history: [ResourceMetrics] = []
    @Published private(set) var jobUsage: [UUID: JobUsage] = [:]
    @Published private(set) var readError: String?
    @Published private(set) var updating = false
    @Published var actionError: String?
    @Published var dashboardVisible = false

    private struct UndoMove {
        let id: UUID
        let index: Int
        let order: [UUID]
        let label: String
    }
    @Published private var previousMove: UndoMove?
    private var budgets = BudgetMonitor()
    private var leftovers = LeftoverMonitor()
    @Published private(set) var alerts: [String] = []
    @Published private(set) var survivors: [String] = []
    private var generation: UInt64 = 0

    init(queue: ResourceQueue = ResourceQueue(), agents: AgentStore? = nil) {
        self.agents = agents
        runtimes = RuntimeStore(queue: queue)
        #if DEBUG
        if CommandLine.arguments.contains("--resource-preview"),
           let path = ProcessInfo.processInfo.environment["NOTCHBOT_RESOURCE_DIR"], !path.isEmpty {
            reader = QueueReader(queue: ResourceQueue(directory: URL(fileURLWithPath: path, isDirectory: true)))
            return
        }
        #endif
        reader = QueueReader(queue: queue)
    }

    var undoLabel: String? { previousMove?.label }
    var canUndoMove: Bool { previousMove != nil && !updating }

    func poll(detailed: Bool) async {
        while !Task.isCancelled {
            if !updating { await refresh() }
            try? await Task.sleep(for: .seconds(detailed ? 2 : 8))
        }
    }

    func refresh() async {
        generation &+= 1
        let ticket = generation
        do {
            let sessions = agents?.sessions ?? []
            let identifiers = Dictionary(grouping: sessions.compactMap { session in
                session.pid.map { (pid: $0, session: session) }
            }, by: \.pid)
            let unique = identifiers.compactMapValues { $0.count == 1 ? $0.first?.session : nil }
            let (next, usage, processes) = try await reader.read(pids: Set(unique.keys))
            guard !Task.isCancelled, ticket == generation else { return }
            if let previousMove, next.queue.waiting.map(\.id) != previousMove.order {
                self.previousMove = nil
            }
            let now = next.metrics.measuredAt
            history.removeAll { now.timeIntervalSince($0.measuredAt) > 300 || $0.measuredAt >= now }
            history.append(next.metrics)
            var direct: [String: ProcessUsage] = [:]
            for (pid, process) in processes {
                guard let session = unique[pid],
                      session.harness.matchesProcess(process.name) else { continue }
                direct[session.id] = process
            }
            alerts = budgets.evaluate(next, history: history, sessions: sessions, direct: direct, jobs: usage)
            survivors = leftovers.update(queue: next.queue, jobs: usage, sessions: direct)
            sessionUsage = direct
            jobUsage = usage
            snapshot = next
            readError = nil
        } catch {
            guard !Task.isCancelled, ticket == generation else { return }
            previousMove = nil
            alerts = []
            survivors = []
            snapshot = nil
            sessionUsage = [:]
            jobUsage = [:]
            readError = error.localizedDescription
        }
    }

    func move(_ id: UUID, by offset: Int) {
        guard let current = snapshot?.queue.waiting.firstIndex(where: { $0.id == id }) else { return }
        move(id, to: current + offset)
    }

    func move(_ id: UUID, to target: Int) {
        guard let waiting = snapshot?.queue.waiting,
              let source = waiting.firstIndex(where: { $0.id == id }),
              waiting.indices.contains(target), source != target else { return }
        let order = waiting.map(\.id)
        var newOrder = order
        newOrder.remove(at: source)
        newOrder.insert(id, at: target)
        let undo = UndoMove(id: id, index: source, order: newOrder,
                            label: "\(waiting[source].title.clipped(34)) moved to #\(target + 1)")
        apply({ try $0.move(id, to: target, expectedOrder: order) }, onSuccess: { self.previousMove = undo })
    }

    func undoMove() {
        guard let undo = previousMove else { return }
        apply({ try $0.move(undo.id, to: undo.index, expectedOrder: undo.order) },
              onSuccess: { self.previousMove = nil })
    }

    func perform(_ action: @escaping @Sendable (ResourceQueue) throws -> Void) {
        apply(action, onSuccess: {})
    }

    private func apply(_ action: @escaping @Sendable (ResourceQueue) throws -> Void, onSuccess: @escaping () -> Void) {
        guard !updating else { return }
        // Never publish a pre-mutation snapshot after a successful reorder.
        generation &+= 1
        updating = true
        actionError = nil
        Task {
            defer { updating = false }
            do {
                try await reader.apply(action)
                onSuccess()
            } catch {
                actionError = error.localizedDescription
            }
            await refresh()
        }
    }
}
