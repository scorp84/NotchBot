import SwiftUI
import ResourceCore

/// One sampler for both wings and tray. File locking, the CPU sampling interval
/// and process enumeration all stay off the main thread.
private actor QueueReader {
    private let queue: ResourceQueue = {
        #if DEBUG
        if CommandLine.arguments.contains("--resource-preview"),
           let path = ProcessInfo.processInfo.environment["NOTCHBOT_RESOURCE_DIR"], !path.isEmpty {
            return ResourceQueue(directory: URL(fileURLWithPath: path, isDirectory: true))
        }
        #endif
        return ResourceQueue()
    }()

    func snapshot() throws -> QueueSnapshot { try queue.snapshot() }

    func apply(_ action: @Sendable (ResourceQueue) throws -> Void) throws {
        try action(queue)
    }
}

@MainActor
final class ResourceStore: ObservableObject {
    private let reader = QueueReader()
    private var reading = false
    @Published private(set) var snapshot: QueueSnapshot?
    @Published private(set) var readError: String?
    @Published private(set) var updating = false
    @Published var actionError: String?

    var queueActive: Bool {
        guard let queue = snapshot?.queue else { return false }
        return queue.paused || queue.jobs.contains { !$0.state.terminal }
    }

    func poll(detailed: Bool) async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(detailed ? 2 : 8))
        }
    }

    func refresh() async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        do {
            snapshot = try await reader.snapshot()
            readError = nil
        } catch {
            snapshot = nil
            readError = error.localizedDescription
        }
    }

    func perform(_ action: @escaping @Sendable (ResourceQueue) throws -> Void) {
        guard !updating else { return }
        updating = true
        actionError = nil
        Task {
            defer { updating = false }
            do { try await reader.apply(action) }
            catch { actionError = error.localizedDescription }
            await refresh()
        }
    }
}
