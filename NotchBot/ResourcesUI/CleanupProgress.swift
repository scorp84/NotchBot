import SwiftUI

struct RemovalProgress {
    let items: [Worktree]
    var removed = Set<String>()
    var skipped = [String]()
    var stage = "Preparing cleanup"
    var completed: Int { removed.count + skipped.count }
    var finished: Bool { completed == items.count }
    var current: Worktree? { finished ? nil : items[completed] }
    var summary: String { "\(removed.count) removed · \(skipped.count) skipped" }
}

struct CleanupSheet: View {
    @ObservedObject var model: CleanupModel
    let agents: AgentStore
    let items: [Worktree]

    var body: some View {
        Group {
            if let progress = model.removal {
                CleanupProgressView(progress: progress)
            } else {
                CleanupConfirmation(items: items) { backup in
                    model.confirm(items, agents: agents, backup: backup)
                }
            }
        }
        .interactiveDismissDisabled(model.removal?.finished == false)
    }
}

struct CleanupProgressView: View {
    let progress: RemovalProgress
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let color = progress.finished ? (progress.skipped.isEmpty ? Neon.mint : Pulse.gold) : Neon.violet
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                if progress.finished {
                    Image(systemName: progress.skipped.isEmpty ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(color).font(.title2)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(progress.finished ? "Cleanup complete" : "Removing worktrees")
                    .font(.title2.bold())
                Spacer()
                Text("\(progress.completed) of \(progress.items.count)").monospacedDigit().foregroundStyle(color.neonHighlight)
            }
            NeonBar(color: color, fraction: Double(progress.completed) / Double(max(1, progress.items.count)))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: progress.completed)
            if let item = progress.current {
                VStack(alignment: .leading, spacing: 6) {
                    Text(progress.stage).foregroundStyle(ActivityPalette.secondary)
                    Text(item.repo.lastPathComponent + "  /  " + item.branch)
                        .font(.headline).lineLimit(1).truncationMode(.middle).help(item.id)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if progress.finished && !progress.skipped.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(progress.skipped, id: \.self) { reason in
                            Text(reason).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: min(185, CGFloat(progress.skipped.count) * 62))
            }
            HStack {
                Text(progress.summary).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                if progress.finished {
                    Button("Done") { dismiss() }.buttonStyle(DashboardButton(tint: Neon.violet))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.padding(26).frame(width: 568)
    }
}

struct CleanupEmptyState: View {
    let filter: Worktree.Status?
    let searching: Bool
    let hasRows: Bool
    let loading: String?

    private var title: String {
        if let loading { return loading }
        if searching { return "No matching worktrees" }
        if !hasRows { return "No linked worktrees" }
        switch filter {
        case .ready: return "No eligible worktrees left"
        case .review: return "Nothing to review"
        case .protected: return "No protected worktrees"
        case nil: return "No matching worktrees"
        }
    }

    var body: some View {
        VStack(spacing: 9) {
            if loading != nil {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: searching ? "magnifyingglass" : hasRows ? "checkmark.circle" : "externaldrive")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(filter?.tint ?? ActivityPalette.cpu)
            }
            Text(title).font(.headline)
            if loading == nil {
                Text(searching ? "Try another search." : hasRows ? "Clear filters to see all worktrees." : "Add a repository or rescan to check again.")
                    .foregroundStyle(.secondary).font(.callout)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, minHeight: 112, maxHeight: .infinity, alignment: .center)
    }
}
