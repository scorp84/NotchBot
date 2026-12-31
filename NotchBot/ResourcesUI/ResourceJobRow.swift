import SwiftUI
import ResourceCore

struct ResourceJobRow: View {
    @ObservedObject var store: ResourceStore
    let job: ResourceJob
    var position: Int?
    var last = false
    var reason: String?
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

        var icon: String {
            switch self {
            case .cancel: return "xmark.circle"
            case .stop, .request: return "stop.circle"
            case .release: return "lock.open"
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

    private var metadata: String {
        [job.agent, job.project, job.kind.rawValue.capitalized, job.isReservation ? "MCP slot" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func detail(ownerAlive: Bool) -> String {
        if let reason {
            if let change = job.priorityChange {
                return "Reordered #\(change.fromPosition) → #\(change.toPosition) · " + reason
            }
            return reason
        }
        if job.state.terminal {
            return job.state.rawValue.capitalized + (job.exitCode.map { " · Exit \($0)" } ?? "")
        }
        if !ownerAlive { return job.isReservation ? "Disconnected · slot reserved" : "Owner exited · awaiting process group" }
        if job.cancelRequested { return job.isReservation ? "Stop requested" : "Stopping…" }
        return job.isReservation ? "Slot granted" : "Running"
    }

    var body: some View {
        let alive = job.state != .running || job.owner.isAlive
        let action = change(ownerAlive: alive)
        let status = detail(ownerAlive: alive)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                marker.frame(width: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text(job.title)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                    Text(metadata)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                    Text(status)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(!alive || job.cancelRequested ? AgentState.waiting.color : .white.opacity(0.84))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                .help([job.title, metadata, status].joined(separator: "\n"))
                if let position {
                    HStack(spacing: 0) {
                        control("arrow.up.to.line", "Move to front") { move(to: 0) }
                            .disabled(position == 0)
                        control("chevron.up", "Move up") { move(to: position - 1) }
                            .disabled(position == 0)
                        control("chevron.down", "Move down") { move(to: position + 1) }
                            .disabled(last)
                    }
                }
                if let action {
                    control(action.icon, action.rawValue, tint: AgentState.failed.color) {
                        confirming = confirming == action ? nil : action
                    }
                }
            }
            if let action, confirming == action {
                Text(action.message)
                    .font(.system(size: 11))
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 14) {
                    Spacer()
                    Button("Keep") { confirming = nil }
                    Button(action.rawValue) { confirm(action) }
                        .foregroundStyle(AgentState.failed.color)
                }
                .font(.system(size: 12, weight: .semibold))
                .buttonStyle(.plain)
                .frame(height: 24)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.white.opacity(hovering || confirming != nil ? 0.08 : 0), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .contextMenu {
            if let position {
                Button("Move to front") { move(to: 0) }.disabled(position == 0)
                Button("Move up") { move(to: position - 1) }.disabled(position == 0)
                Button("Move down") { move(to: position + 1) }.disabled(last)
                Divider()
                Button("Cancel job…", role: .destructive) { confirming = .cancel }
            }
        }
    }

    @ViewBuilder private var marker: some View {
        if let position {
            Text("\(position + 1)").font(.system(size: 11, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
                .accessibilityLabel("Queue position \(position + 1)")
        } else {
            let success = job.state == .completed
            let running = job.state == .running
            Image(systemName: running ? "play.circle.fill" : success ? "checkmark.circle" : "minus.circle")
                .foregroundStyle(running || success ? AgentState.done.color : .white.opacity(0.65))
                .accessibilityHidden(true)
        }
    }

    private func control(_ icon: String, _ title: String, tint: Color = .white, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 24, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel("\(title), \(job.title)")
    }

    private func move(to index: Int) {
        store.perform { [id = job.id] in try $0.move(id, to: index) }
    }

    private func confirm(_ change: Change) {
        confirming = nil
        store.perform { [id = job.id] queue in
            if change == .release {
                try queue.releaseOrphanedReservation(id)
            } else {
                // A waiting job can start while its confirmation is open.
                let current = try queue.job(id)
                guard current.state == (change == .cancel ? .waiting : .running) else { throw QueueError.invalidState }
                try queue.cancel(id)
            }
        }
    }
}
