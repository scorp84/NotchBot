import SwiftUI

enum CleanupSelection {
    static func eligible(_ rows: [Worktree], kept: Set<String>, filter: Worktree.Status?) -> Set<String> {
        guard filter == nil || filter == .ready else { return [] }
        return Set(rows.filter { $0.status == .ready && !kept.contains($0.id) }.map(\.id))
    }
}

struct DashboardButton: ButtonStyle {
    var tint: Color? = nil
    var height: CGFloat = 44
    var padding: CGFloat = 16
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let color = tint ?? .white
        let shape = RoundedRectangle(cornerRadius: 12)
        configuration.label
            .font(.system(size: 13, weight: .semibold)).lineLimit(1)
            .foregroundStyle(enabled ? .white : .white.opacity(0.5))
            .padding(.horizontal, padding).frame(height: height)
            .background {
                shape.fill(LinearGradient(colors: [color.opacity(tint == nil ? 0.095 : 0.68),
                                                   color.opacity(tint == nil ? 0.04 : 0.32)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
                    .opacity(enabled ? 1 : 0.32)
                shape.fill(.white.opacity(configuration.isPressed ? 0.15 : hovered && enabled ? 0.06 : 0))
            }
            .overlay(shape.strokeBorder(color.opacity(tint == nil ? 0.13 : enabled ? 0.75 : 0.28)))
            .shadow(color: enabled && tint != nil ? color.opacity(0.23) : .clear, radius: 8)
            .contentShape(shape).onHover { hovered = $0 }
    }
}

struct CleanupFilter: View {
    let state: Worktree.Status
    let items: [Worktree]
    let active: Bool
    @State private var hovered = false

    var body: some View {
        let measured = items.compactMap(\.bytes)
        let tint = state.tint
        let shape = RoundedRectangle(cornerRadius: 14)
        HStack(spacing: 11) {
            Image(systemName: active ? "checkmark.circle.fill" : state.symbol)
                .font(.system(size: 16, weight: .medium)).foregroundStyle(tint)
                .shadow(color: tint.opacity(0.62), radius: 5)
                .frame(width: 34, height: 34).background(tint.opacity(0.10), in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(state.rawValue).font(.system(size: 13, weight: .semibold))
                Text("\(items.count) worktrees").font(.caption).foregroundStyle(ActivityPalette.secondary)
            }
            Spacer(minLength: 0)
            Text(!items.isEmpty && measured.isEmpty ? "—" :
                    (measured.count < items.count ? "≥ " : "") + CleanupStorage.size(measured.reduce(0,+)))
                .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(tint.neonHighlight).minimumScaleFactor(0.72)
        }
        .lineLimit(1).padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 66)
        .background(shape.fill(LinearGradient(colors: [tint.opacity(active ? 0.25 : hovered ? 0.17 : 0.10), tint.opacity(0.02)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing)))
        .overlay(shape.strokeBorder(tint.opacity(active ? 0.85 : hovered ? 0.48 : 0.18)))
        .shadow(color: active ? tint.opacity(0.22) : .clear, radius: 6)
        .contentShape(shape).onHover { hovered = $0 }
    }
}

struct CleanupConfirmation: View {
    let items: [Worktree]
    let confirm: (Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var backup = false

    var body: some View {
        let ignored = items.reduce(0) { $0 + ($1.ignoredEntries ?? 0) }
        VStack(alignment: .leading, spacing: 16) {
            Text("Remove \(items.count) \(items.count == 1 ? "worktree" : "worktrees")?").font(.title2.bold())
            Text("The selected folders will be removed. Git branches and commits stay in the repository.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.branch).bold()
                            Text(item.id).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                            if let paths = item.ignoredPaths, !paths.isEmpty {
                                DisclosureGroup("\(paths.count) ignored files or directories") {
                                    ForEach(paths, id: \.self) { path in
                                        Text(path).font(.caption.monospaced()).textSelection(.enabled)
                                    }
                                }.foregroundStyle(Pulse.gold)
                            }
                            DisclosureGroup("Why eligible?") { WorktreeEvidence(item: item, kept: false) }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 12))
                    }
                }
            }.frame(maxHeight: 250)
            Toggle("Create a verified ZIP backup for each worktree", isOn: $backup)
                .toggleStyle(.switch).tint(Neon.violet)
            if backup {
                Text("Saved to ~/.notchbot/backups, including ignored files. If verification fails, the worktree stays in place.")
                    .foregroundStyle(.secondary)
            } else if ignored > 0 {
                Label("\(ignored) ignored files or directories will be permanently removed without a backup. Git cannot restore their local contents.",
                      systemImage: "exclamationmark.triangle.fill").foregroundStyle(Pulse.gold)
            } else {
                Text("No ZIP backup will be created.").foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DashboardButton())
                Button(backup ? "Back up and remove" : "Remove without backup", role: .destructive) {
                    confirm(backup)
                }.buttonStyle(DashboardButton(tint: Pulse.coral))
            }
        }.padding(24).frame(width: 568)
    }
}
