import SwiftUI
import ResourceCore

struct ResourceJobRow: View {
    @ObservedObject var store: ResourceStore
    let job: ResourceJob
    let compact: Bool
    var position: Int?
    var last = false
    var reason: String?
    var paused = false
    var usage: JobUsage?
    var expanded = false
    var toggleProcesses: (() -> Void)?

    @State private var hovering = false
    @State private var confirming: Change?

    private enum Change: String {
        case cancel = "Cancel job"
        case stop = "Stop job"
        case request = "Request stop"
        case release = "Release slot"

        var message: String {
            switch self {
            case .cancel: return "Remove this job from the queue?"
            case .stop: return "Terminate this command? Partial build or render output may remain."
            case .request: return "Ask the agent to stop its tool and release the slot? The agent must handle the request."
            case .release: return "The agent disconnected. Only release this slot after verifying the external workload has ended."
            }
        }
    }

    private func change(ownerAlive: Bool) -> Change? {
        if job.state == .waiting { return .cancel }
        guard job.state == .running else { return nil }
        if !ownerAlive { return job.isReservation ? .release : nil }
        guard !job.cancelRequested else { return nil }
        return job.isReservation ? .request : .stop
    }

    private var harness: Harness? {
        Harness.named(job.agent) ?? Harness.allCases.first { $0.matchesProcess(job.agent) }
    }

    private var waitingMetadata: String { [job.project, job.agentDisplayName, !job.hasProfile || compact ? "" : store.snapshot?.queue.budget(for: job).label ?? ""].joinedQueueMetadata }

    private var waitingDetail: String {
        [job.priorityChange?.message, reason].compactMap { $0 }.joinedQueueMetadata
    }

    var body: some View {
        let alive = job.state != .running || job.owner.isAlive
        let action = change(ownerAlive: alive)
        VStack(alignment: .leading, spacing: 0) {
            if position != nil || job.state == .running {
                queueRow(ownerAlive: alive, action: action)
            } else {
                recentRow
            }
            if let action, confirming == action {
                confirmation(action)
            }
        }
        .background(.white.opacity(hovering || confirming != nil ? 0.025 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu { jobActions(action) }
    }

    @ViewBuilder private func jobActions(_ action: Change?) -> some View {
        if let position, position > 0 || !last {
            Button("Move to top") { store.move(job.id, to: 0) }.disabled(position == 0 || store.updating)
            Button("Move up") { store.move(job.id, by: -1) }.disabled(position == 0 || store.updating)
            Button("Move down") { store.move(job.id, by: 1) }.disabled(last || store.updating)
            Divider()
        }
        if let action {
            Button(action.rawValue + "…", role: .destructive) { confirming = action }
                .disabled(store.updating)
        }
    }

    private func queueRow(ownerAlive: Bool, action: Change?) -> some View {
        let running = position == nil
        let multiple = position != nil && (position != 0 || !last)
        let warning = running ? runningStatus(ownerAlive: ownerAlive) : nil
        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 10) {
                if multiple, let position {
                    Text("\(position + 1)").font(.caption.monospacedDigit()).foregroundStyle(QueueDisplay.sub)
                        .frame(width: 16).accessibilityLabel("Queue position \(position + 1)")
                } else if !running {
                    Color.clear.frame(width: 16)
                }
                if running, let toggleProcesses {
                    Button(action: toggleProcesses) {
                        HStack(spacing: 10) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(QueueDisplay.mint)
                                .frame(width: 16).accessibilityHidden(true)
                            jobIdentity
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint(expanded ? "Hide resource details" : "Show resource details")
                    .help(expanded ? "Hide resource details" : "Show resource details")
                } else {
                    jobIdentity.help([job.title, waitingDetail].joined(separator: "\n"))
                }
                elapsed(since: running ? job.startedAt : job.submittedAt, title: running ? "Elapsed" : "Wait time")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(running ? QueueDisplay.ink : QueueDisplay.sub)
                    .frame(width: 62, alignment: .trailing)
                if action != nil || multiple {
                    Menu { jobActions(action) } label: { Image(systemName: "ellipsis") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .frame(width: 25, height: 28).accessibilityLabel("Actions for \(job.title)")
                } else {
                    Color.clear.frame(width: 25, height: 28)
                }
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(QueueDisplay.gold).font(.callout).padding(.leading, compact ? 62 : 66)
            }
            if expanded && running {
                HStack(spacing: 14) {
                    if compact { Text("GPU " + (usage?.gpu?.rawValue ?? QueueDisplay.unavailable)) }
                    if let budget = job.admittedGiB { Text("Budget \(budget) GiB") }
                    if let name = usage?.mainProcess?.name { Text(name).lineLimit(1) }
                }
                .font(.system(size: 12).monospacedDigit()).foregroundStyle(QueueDisplay.sub)
                .padding(.leading, compact ? 62 : 66)
                if !compact {
                    QueueProcessTree(processes: usage?.processes ?? [], primaryPID: usage?.mainProcess?.pid)
                        .padding(.leading, 26)
                }
            }
        }.padding(.vertical, compact ? 12 : 16)
    }

    private var jobIdentity: some View {
        HStack(spacing: 10) {
            ApplicationIcon(process: usage?.mainProcess, bundleID: job.applicationBundleID, size: compact ? 26 : 30) {
                agentMark(size: compact ? 26 : 30)
            }
            jobLabels
        }
    }

    private func inlineMetric(_ label: String, _ value: String) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(QueueDisplay.muted)
            Text(value).monospacedDigit().foregroundStyle(QueueDisplay.ink)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var jobLabels: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(job.title).font(.system(size: compact ? 14 : 15, weight: .semibold)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                Text(position == nil ? [job.project, job.agentDisplayName, job.isReservation ? "MCP slot" : ""].joinedQueueMetadata : waitingMetadata)
                    .foregroundStyle(QueueDisplay.sub).lineLimit(1).truncationMode(.middle)
                if job.state == .running {
                    Spacer(minLength: 0)
                    inlineMetric("CPU", QueueDisplay.percent(usage?.cpu))
                    inlineMetric("RAM", QueueDisplay.memory(usage?.memoryBytes))
                    if !compact {
                        inlineMetric("GPU", usage?.gpu?.rawValue ?? QueueDisplay.unavailable)
                            .help("Job GPU activity · — means no reliable reading")
                    }
                }
            }.font(.system(size: compact ? 12 : 13))
            if let position, !paused, let reason, position == 0 || (!compact && reason != "Waiting for earlier job") {
                Text(reason).foregroundStyle(QueueDisplay.sub).font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let priority = job.priorityChange, position != nil {
                Text(priority.message).font(.caption).foregroundStyle(QueueDisplay.gold)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func runningStatus(ownerAlive: Bool) -> String? {
        if !ownerAlive {
            return job.isReservation ? "Disconnected · slot reserved" : "Owner exited · awaiting process group"
        }
        if job.cancelRequested {
            return job.isReservation ? "Stop requested" : "Stopping…"
        }
        if job.suspended == true { return "Process suspended · slot held until exit" }
        if job.observation?.stressed == true { return "Resource stress observed · no new overlap" }
        return nil
    }

    private func elapsed(since start: Date?, title: String) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let time = QueueDisplay.elapsed(since: start, now: context.date)
            Text(time)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .accessibilityLabel(title)
                .accessibilityValue(start == nil ? "Unavailable" : time)
        }
    }

    private var recentRow: some View {
        HStack(spacing: 10) {
            ApplicationIcon(bundleID: job.applicationBundleID, size: 22) {
                Image(systemName: job.state == .completed ? "checkmark.circle" : "minus.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(job.state == .completed ? QueueDisplay.mint : QueueDisplay.sub)
            }
            jobText(title: job.title, subtitle: waitingMetadata, fontSize: 13)
                .help(job.waitDetails)
            Spacer(minLength: 8)
            Text((job.endReason ?? job.state.rawValue.capitalized) + (job.exitCode.map { " · Exit \($0)" } ?? ""))
                .font(.system(size: 12))
                .foregroundStyle(QueueDisplay.sub)
        }
        .frame(minHeight: 49)
    }

    private func jobText(title: String, subtitle: String, fontSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(QueueDisplay.ink)
                .lineLimit(1)
            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: compact ? 12 : 13))
                    .foregroundStyle(QueueDisplay.sub)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func agentMark(size: CGFloat) -> some View {
        if let harness {
            HarnessIcon(harness: harness, size: size)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            Image(systemName: "terminal")
                .font(.system(size: size * 0.73, weight: .medium))
                .foregroundStyle(QueueDisplay.sub)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        }
    }

    private func confirmation(_ action: Change) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(action.message)
                .font(.system(size: 12))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Spacer()
                Button("Keep") { confirming = nil }
                    .buttonStyle(QueueActionStyle(height: 27))
                Button(action.rawValue) { confirm(action) }
                    .buttonStyle(QueueActionStyle(height: 27, tint: AgentState.failed.color))
                    .disabled(store.updating)
            }
        }
        .padding(10)
        .background(AgentState.failed.color.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .padding(.bottom, 8)
    }

    private func confirm(_ change: Change) {
        confirming = nil
        store.perform { [id = job.id] queue in
            if change == .release {
                try queue.releaseOrphanedReservation(id)
            } else {
                try queue.cancel(id, expectedState: change == .cancel ? .waiting : .running)
            }
        }
    }
}

private extension [String] {
    var joinedQueueMetadata: String { filter { !$0.isEmpty }.joined(separator: " · ") }
}
