import SwiftUI
import ResourceCore

@MainActor
final class RuntimeStore: ObservableObject {
    @Published private(set) var rows = [RuntimeResource]()
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private var kept = Set<String>()
    private var announced = Set<String>()
    private var monitor = RuntimeMonitor()
    private let queue: ResourceQueue
    var onSuggestion: ((RuntimeResource) -> Bool)?

    init(queue: ResourceQueue) { self.queue = queue }

    var suggestion: RuntimeResource? { rows.first { $0.suggested && !kept.contains($0.id) } }
    func isKept(_ item: RuntimeResource) -> Bool { kept.contains(item.id) }
    func keep(_ item: RuntimeResource) { kept.insert(item.id) }
    func reconsider(_ item: RuntimeResource) { kept.remove(item.id) }

    func poll() async {
        guard !CommandLine.arguments.contains("--resource-preview") else { return }
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let scanned = try await Task.detached(priority: .utility) { [queue] in
                try RuntimeCleanup().scan(queue.snapshot().queue)
            }.value
            rows = monitor.update(scanned, now: Date())
            let live = Set(rows.map(\.id))
            kept.formIntersection(live)
            announced.formIntersection(live)
            if let item = rows.first(where: { $0.suggested && !kept.contains($0.id) && !announced.contains($0.id) }),
               onSuggestion?(item) == true { announced.insert(item.id) }
        } catch {
            rows = monitor.update([], now: Date())
            message = "Could not check running devices. \(error.localizedDescription)"
        }
    }

    func shutdown(_ item: RuntimeResource) {
        guard !busy, !isKept(item), rows.contains(where: { $0.id == item.id && $0.suggested }) else {
            message = "Device status changed. Review it again."
            return
        }
        busy = true
        message = "Checking \(item.name)…"
        Task {
            do {
                try await Task.detached(priority: .utility) { [queue] in
                    try RuntimeCleanup().shutdown(item, queue: queue)
                }.value
                message = "\(item.name) shut down."
            } catch {
                message = error.localizedDescription
            }
            busy = false
            await refresh()
        }
    }
}

struct RuntimeCleanupView: View {
    @ObservedObject var store: RuntimeStore
    @State private var pending: RuntimeResource?

    var body: some View {
        if !store.rows.isEmpty || store.message != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("Devices and build services", systemImage: "memorychip").font(.headline)
                    Spacer()
                    Text("Memory footprint").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(store.rows) { item in
                    HStack(spacing: 10) {
                        Image(systemName: icon(item)).frame(width: 20).foregroundStyle(QueueDisplay.ice)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name).lineLimit(1).help(item.name)
                            Text(detail(item)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 10)
                        if store.isKept(item) {
                            Button("Undo Keep") { store.reconsider(item) }
                        } else if item.suggested {
                            Button("Keep running") { store.keep(item) }
                            if item.target.deviceClass != nil {
                                Button("Shut down…") { pending = item }.disabled(store.busy)
                            } else {
                                Button("Inspect") { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app")) }
                            }
                        }
                        Text(QueueDisplay.memory(item.bytes)).monospacedDigit().frame(minWidth: 82, alignment: .trailing)
                    }
                    .controlSize(.small)
                }
                if let message = store.message { Text(message).font(.callout).foregroundStyle(QueueDisplay.ice) }
                Divider()
            }
            .padding(.vertical, 12)
            .alert("Shut down \(pending?.name ?? "device")?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), presenting: pending) { item in
                Button("Cancel", role: .cancel) {}
                Button("Shut down", role: .destructive) { store.shutdown(item) }
            } message: { _ in
                Text("Open apps on this device will close. Unsaved work may be lost. NotchBot will recheck the device and queue before shutdown.")
            }
        }
    }

    private func icon(_ item: RuntimeResource) -> String {
        switch item.target {
        case .service: return "hammer"
        case .unidentified: return "questionmark.circle"
        default: return "iphone"
        }
    }

    private func detail(_ item: RuntimeResource) -> String {
        if let protection = item.protection { return protection }
        if store.isKept(item) { return "Kept until this device exits" }
        if item.target == .mirrored { return "Screen mirroring attached · check the host app before shutdown" }
        if item.target == .unidentified { return "Unverified device · PID \(item.process.pid) · manual review only" }
        let minutes = item.quietSeconds / 60
        let elapsed = minutes == 0 ? "under a minute" : "\(minutes) min"
        if item.target == .service { return "Low CPU for \(elapsed) · PID \(item.process.pid) · review only" }
        return item.suggested ? "No use detected for \(elapsed). Shut down?" : "Checking for activity · \(elapsed)"
    }
}

struct DeviceSuggestion: View {
    let item: RuntimeResource
    let review: () -> Void
    var body: some View {
        Button(action: review) {
            HStack(spacing: 10) {
                Image(systemName: "iphone").foregroundStyle(QueueDisplay.ice)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.target.deviceClass == nil ? "Review device activity?" : "Shut down idle device?")
                        .font(.system(size: 12, weight: .semibold))
                    Text("\(item.name) · \(QueueDisplay.memory(item.bytes)) · \(item.quietSeconds / 60) min quiet")
                        .foregroundStyle(.secondary).font(.system(size: 11)).lineLimit(1)
                }
                Spacer()
                Text("Review ↗").font(.caption).foregroundStyle(QueueDisplay.ice)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
