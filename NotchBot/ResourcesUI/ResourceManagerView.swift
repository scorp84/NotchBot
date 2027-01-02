import SwiftUI
import ResourceCore

struct ResourceManagerView: View {
    @ObservedObject var store: ResourceStore
    let compact: Bool
    let onHeight: (CGFloat) -> Void
    var focusedJob: UUID? = nil
    var searchText = ""

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showRecent = false
    @State private var expandedJobs: Set<UUID> = []
    @State private var dropTarget: UUID?

    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var isSearching: Bool { !query.isEmpty }

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    if !compact {
                        header(store.snapshot?.metrics)
                        QueueRule()
                    }
                    if let snapshot = store.snapshot {
                        warnings(snapshot)
                        jobs(snapshot)
                    } else if let error = store.readError {
                        warning("Cannot read the resource queue. " + error, button: "Try again") {
                            Task { await store.refresh() }
                        }
                    } else {
                        ProgressView("Reading resources…")
                            .controlSize(.small)
                            .frame(maxWidth: .infinity, minHeight: 100)
                    }
                }
                .foregroundStyle(QueueDisplay.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                // Measure the document, including wrapped reasons and confirmations.
                .background {
                    if compact {
                        GeometryReader { geometry in
                            Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in
                                onHeight(height)
                            }
                        }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: visibleFocusedJob, initial: true) { _, job in
                guard let job else { return }
                expandedJobs.insert(job)
                Task { @MainActor in
                    await Task.yield()
                    reader.scrollTo(job)
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var visibleFocusedJob: UUID? {
        guard !compact, let focusedJob,
              store.snapshot?.queue.running.contains(where: { $0.id == focusedJob && matches($0) }) == true
        else { return nil }
        return focusedJob
    }

    private func header(_ metrics: ResourceMetrics?) -> some View {
        HStack(spacing: 16) {
            Text("Job queue").font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if let metrics {
                let pressure = metrics.memoryPressure
                HStack(spacing: 10) {
                    Text("Mac CPU " + QueueDisplay.percent(metrics.cpuLoad))
                    Text("GPU " + QueueDisplay.percent(metrics.gpuLoad))
                    Text("Memory pressure " + pressure)
                        .foregroundStyle(pressure == "normal" ? QueueDisplay.sub : LoadLevel.health(pressure).tint)
                }
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(QueueDisplay.sub)
                .help("Thermal: \(metrics.thermal) · Swap: \(QueueDisplay.memory(metrics.swapBytes)) · Estimated free + file cache: \(QueueDisplay.memory(metrics.reclaimableBytes))")
            }
            QueuePauseButton(store: store, compact: false)
        }
        .lineLimit(1).padding(.vertical, 18)
    }

    @ViewBuilder private func warnings(_ snapshot: QueueSnapshot) -> some View {
        if snapshot.queue.learningUnavailable {
            warning("Cannot read learning history. Jobs will run one at a time.")
        }
        let unmanaged = snapshot.queue.unmanagedWorkloads(metrics: snapshot.metrics)
        if !unmanaged.isEmpty {
            let names = Set(unmanaged.map(\.name)).sorted().joined(separator: ", ")
            warning("Unmanaged: \(names). Peak jobs wait.")
        }
        if let error = store.actionError {
            warning(error, button: "Dismiss") { store.actionError = nil }
        }
    }

    private func warning(_ message: String, button: String? = nil, action: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Label(message, systemImage: "exclamationmark.triangle")
                .foregroundStyle(QueueDisplay.gold)
                .fixedSize(horizontal: false, vertical: true)
            if let button, let action {
                Spacer(minLength: 6)
                Button(button, action: action)
                    .buttonStyle(QueueActionStyle(height: 28))
            }
        }
        .font(.system(size: 12))
        .padding(.vertical, 9)
    }

    private func matches(_ job: ResourceJob) -> Bool {
        guard isSearching else { return true }
        return [job.title, job.agent, job.agentDisplayName, job.project, job.kind.rawValue].contains {
            $0.localizedStandardContains(query)
        } || store.jobUsage[job.id]?.processes.contains {
            $0.name.localizedStandardContains(query) || String($0.pid).contains(query)
        } == true
    }

    @ViewBuilder private func jobs(_ snapshot: QueueSnapshot) -> some View {
        let queue = snapshot.queue
        let running = queue.running.filter(matches)
        let waiting = queue.waiting
        let visibleWaiting = waiting.enumerated().filter { matches($0.element) }
        let recent = Array(queue.jobs.filter { $0.state.terminal && matches($0) }
            .sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
            .prefix(10))

        if isSearching && running.isEmpty && visibleWaiting.isEmpty && recent.isEmpty {
            emptyRow("No jobs match your search")
        }
        if running.isEmpty && waiting.isEmpty && !isSearching {
            emptyRow("Queue is empty")
        }
        if !running.isEmpty {
            sectionHeading("Running", count: running.count, total: queue.running.count)
            ForEach(running) { job in
                ResourceJobRow(store: store, job: job, compact: compact,
                               usage: store.jobUsage[job.id], expanded: expandedJobs.contains(job.id),
                               toggleProcesses: { toggleProcesses(job.id) })
                    .id(job.id)
                if job.id != running.last?.id || !visibleWaiting.isEmpty { QueueRule() }
            }
        }
        if !visibleWaiting.isEmpty {
            sectionHeading("Waiting", count: visibleWaiting.count, total: waiting.count)
            ForEach(visibleWaiting, id: \.element.id) { index, job in
                waitingRow(job, index: index, queue: queue, metrics: snapshot.metrics)
                if job.id != visibleWaiting.last?.element.id { QueueRule() }
            }
        }
        if queue.paused {
            Label(queue.running.isEmpty ? "New starts paused." : "New starts paused. Active jobs continue.", systemImage: "pause")
                .font(.system(size: compact ? 12 : 13)).foregroundStyle(QueueDisplay.gold).padding(.vertical, 12)
        }
        if !recent.isEmpty { recentJobs(recent) }
    }

    private func toggleProcesses(_ id: UUID) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
            if expandedJobs.remove(id) == nil { expandedJobs.insert(id) }
        }
    }

    private func sectionHeading(_ label: String, count: Int, total: Int) -> some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: compact ? 13 : 14, weight: .semibold))
            if total > 1 {
                Text(total == count ? "\(count)" : "\(count) of \(total)").monospacedDigit()
            }
            if !compact && label == "Waiting" && total > 1 {
                Spacer()
                Text("Drag to reorder").font(.caption).foregroundStyle(QueueDisplay.muted)
            }
        }
        .foregroundStyle(QueueDisplay.sub)
        .padding(.top, compact ? 12 : 18)
        .accessibilityAddTraits(.isHeader)
    }

    private func waitingRow(_ job: ResourceJob, index: Int, queue: QueueState, metrics: ResourceMetrics) -> some View {
        var reason = queue.blockReason(for: job.id, metrics: metrics) ?? "Ready to start"
        if !compact, reason == QueueState.peakBusyReason, let active = queue.running.first(where: { $0.kind.peak }) {
            reason = "Waiting for \(active.title) to finish"
        }
        return ResourceJobRow(store: store, job: job, compact: compact, position: index,
                              last: index == queue.waiting.count - 1, reason: reason, paused: queue.paused)
            .background {
                if dropTarget == job.id && !store.updating {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(QueueDisplay.ice.opacity(0.10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8).strokeBorder(QueueDisplay.ice.opacity(0.55))
                        }
                }
            }
            .draggable(job.id.uuidString)
            .dropDestination(for: String.self) { values, _ in
                dropTarget = nil
                guard !store.updating, let value = values.first, let id = UUID(uuidString: value), id != job.id,
                      let waiting = store.snapshot?.queue.waiting,
                      let destination = waiting.firstIndex(where: { $0.id == job.id }),
                      waiting.contains(where: { $0.id == id })
                else { return false }
                store.move(id, to: destination)
                return true
            } isTargeted: { targeted in
                if targeted {
                    dropTarget = job.id
                } else if dropTarget == job.id {
                    dropTarget = nil
                }
            }
            .disabled(store.updating)
    }

    @ViewBuilder private func recentJobs(_ jobs: [ResourceJob]) -> some View {
        QueueRule()
        if isSearching {
            Text("Recent")
                .font(.system(size: 13, weight: .semibold))
                .frame(height: 33)
                .accessibilityAddTraits(.isHeader)
        } else {
            Button { showRecent.toggle() } label: {
                Label("Recent", systemImage: showRecent ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(QueueDisplay.sub)
                    .frame(maxWidth: .infinity, minHeight: 33, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showRecent ? "Expanded" : "Collapsed")
        }
        if isSearching || showRecent {
            ForEach(jobs) { job in
                ResourceJobRow(store: store, job: job, compact: compact)
                QueueRule()
            }
        }
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(QueueDisplay.sub)
            .frame(minHeight: compact ? 52 : 70, alignment: .leading)
    }
}

struct QueuePauseButton: View {
    @ObservedObject var store: ResourceStore
    var compact = true

    var body: some View {
        let paused = store.snapshot?.queue.paused == true
        Button {
            store.perform { try $0.setPaused(!paused) }
        } label: {
            Label(paused ? "Resume queue" : "Pause queue", systemImage: paused ? "play" : "pause")
        }
        .buttonStyle(QueueActionStyle(height: compact ? 29 : 33, fontSize: compact ? 12 : 13,
                                      tint: paused ? QueueDisplay.gold : QueueDisplay.ink))
        .disabled(store.snapshot == nil || store.updating)
        .help(paused ? "Allow queued jobs to start" : "Pause new starts. Active jobs continue.")
    }
}
