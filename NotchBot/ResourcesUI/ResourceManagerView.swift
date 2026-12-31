import SwiftUI
import ResourceCore

struct ResourceManagerView: View {
    @ObservedObject var store: ResourceStore
    let onHeight: (CGFloat) -> Void
    @State private var showRecent = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 8) {
                if let snapshot = store.snapshot {
                    ResourceMeters(snapshot: snapshot)
                    warnings(snapshot)
                    Divider()
                    jobs(snapshot)
                        .disabled(store.updating)
                } else if let error = store.readError {
                    notice("Cannot read the resource queue. " + error)
                    Button("Try again") { Task { await store.refresh() } }
                        .buttonStyle(.plain)
                        .padding(8)
                } else {
                    ProgressView("Reading resources…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, minHeight: 100)
                }
            }
            .foregroundStyle(.white)
            .padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            // Measure the document, never the clipped viewport. This includes
            // wrapped warnings, inline confirmations and expanded history.
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                onHeight(height)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder private func warnings(_ snapshot: QueueSnapshot) -> some View {
        let unmanaged = snapshot.queue.unmanagedWorkloads(metrics: snapshot.metrics)
        if !unmanaged.isEmpty {
            let names = Set(unmanaged.map(\.name)).sorted().joined(separator: ", ")
            notice("Unmanaged: \(names). Peak jobs wait.")
        }
        if let error = store.actionError {
            HStack {
                notice(error)
                Button("Dismiss") { store.actionError = nil }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
            }
        }
    }

    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(AgentState.waiting.color)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
    }

    @ViewBuilder private func jobs(_ snapshot: QueueSnapshot) -> some View {
        let queue = snapshot.queue
        let running = queue.running
        let waiting = queue.waiting
        let recent = queue.jobs.filter { $0.state.terminal }
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }.prefix(10)
        HStack(spacing: 8) {
            heading("Running", count: running.count, icon: "play.fill", tint: AgentState.done.color)
            Spacer(minLength: 4)
            Button {
                store.perform { try $0.setPaused(!queue.paused) }
            } label: {
                Label(queue.paused ? "Resume queue" : "Pause queue",
                      systemImage: queue.paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(queue.paused ? AgentState.waiting.color : .white)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(.white.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(queue.paused ? "Allow queued jobs to start" : "Pause new starts. Active jobs continue.")
        }
        .padding(.trailing, 6)
        if running.isEmpty {
            emptyRow("No managed jobs running")
        }
        ForEach(running) { job in
            ResourceJobRow(store: store, job: job)
        }
        heading("Waiting", count: waiting.count, icon: "clock", tint: Harness.codex.tint)
        if waiting.isEmpty {
            emptyRow("No jobs waiting")
        }
        ForEach(Array(waiting.enumerated()), id: \.element.id) { index, job in
            let reason = queue.blockReason(for: job.id, metrics: snapshot.metrics) ?? "Ready to start"
            ResourceJobRow(store: store, job: job, position: index, last: index == waiting.count - 1, reason: reason)
                .draggable(job.id.uuidString)
                .dropDestination(for: String.self) { values, _ in
                    guard let value = values.first, let id = UUID(uuidString: value), id != job.id,
                          waiting.contains(where: { $0.id == id }) else { return false }
                    store.perform { try $0.move(id, to: index) }
                    return true
                }
        }
        if !recent.isEmpty {
            Divider()
            Button { showRecent.toggle() } label: {
                Label("Recent", systemImage: showRecent ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showRecent ? "Expanded" : "Collapsed")
            if showRecent {
                ForEach(recent) { job in
                    ResourceJobRow(store: store, job: job)
                }
            }
        }
    }

    private func heading(_ title: String, count: Int, icon: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(tint).font(.system(size: 10, weight: .bold))
            Text(title)
            Text("\(count)").monospacedDigit().foregroundStyle(.white.opacity(0.7))
        }
        .font(.system(size: 12, weight: .semibold))
        .frame(height: 22)
        .padding(.leading, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(.isHeader)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.66))
            .padding(.leading, 26)
            .padding(.bottom, 4)
    }
}
