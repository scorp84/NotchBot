import SwiftUI
import ResourceCore

@MainActor
final class CleanupModel: ObservableObject {
    @Published var rows: [Worktree] = []
    @Published var selected = Set<String>()
    @Published var busy = false
    @Published var progress: Double?
    @Published var removal: RemovalProgress?
    @Published var scannedAt: Date?
    var started = false
    @Published var message = "Scan ~/DEV or choose a repository."
    @Published var kept = Set(UserDefaults.standard.stringArray(forKey: "cleanup.kept") ?? []) {
        didSet { UserDefaults.standard.set(Array(kept), forKey: "cleanup.kept") }
    }
    private let service = WorktreeCleanup()
    private var extra = UserDefaults.standard.stringArray(forKey: "cleanup.roots") ?? []

    func choose(agents: AgentStore) {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        extra = Array(Set(extra + picker.urls.map(\.path)))
        UserDefaults.standard.set(extra, forKey: "cleanup.roots")
        scan(agents: agents)
    }

    private static func sessions(_ agents: AgentStore) -> [String] {
        agents.sessions.filter { $0.state == .working || $0.state == .waiting }.compactMap(\.cwd)
            .map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    }

    func scan(agents: AgentStore) {
        guard !busy else { return }
        busy = true
        started = true
        progress = 0
        scannedAt = nil
        rows = []
        selected = []
        message = "Reading Git worktrees…"
        let active = Self.sessions(agents)
        Task.detached(priority: .utility) { [extra, service] in
            let fm = FileManager.default
            let dev = fm.homeDirectoryForCurrentUser.appendingPathComponent("DEV")
            let repos = (try? fm.contentsOfDirectory(at: dev, includingPropertiesForKeys: nil))?.filter {
                fm.fileExists(atPath: $0.appendingPathComponent(".git").path)
            } ?? []
            do {
                let paths = try service.busyPaths() + active
                var seen = Set<String>()
                var failures = 0
                var items = [Worktree]()
                for repo in repos + extra.map({ URL(fileURLWithPath: $0) }) {
                    guard let linked = try? service.list(repo) else { failures += 1; continue }
                    items += linked.filter { seen.insert($0.id).inserted }
                }
                let total = items.count
                for (index, item) in items.enumerated() {
                    let result = service.inspect(item, active: paths, linkedPaths: seen)
                    await MainActor.run {
                        self.rows.append(result)
                        self.progress = Double(index + 1) / Double(total)
                        self.message = "Checked \(index + 1) of \(total)"
                    }
                }
                let note = failures == 0 ? "" : " · \(failures) repositories unavailable"
                await MainActor.run {
                    self.progress = nil
                    self.scannedAt = Date()
                    self.message = "\(total) linked worktrees" + note
                    self.busy = false
                }
            } catch {
                await MainActor.run { self.message = error.localizedDescription; self.busy = false; self.progress = nil }
            }
        }
    }

    func confirm(_ batch: [Worktree], agents: AgentStore, backup: Bool) {
        guard !busy, !batch.isEmpty else { return }
        busy = true
        removal = RemovalProgress(items: batch)
        Task.detached(priority: .utility) { [service] in
            for item in batch {
                do {
                    _ = try service.removeConfirmed(item, backup: backup, stage: { stage in
                        DispatchQueue.main.sync { self.removal?.stage = stage }
                    }) {
                        let active = DispatchQueue.main.sync { Self.sessions(agents) }
                        let queue = try ResourceQueue().snapshot().queue
                        let projects = [item.repo.lastPathComponent, item.folder.lastPathComponent]
                        if (queue.running + queue.waiting).contains(where: { job in
                            projects.contains { $0.caseInsensitiveCompare(job.project) == .orderedSame }
                        }) { throw CleanupError("Project has queued or running work") }
                        return active
                    }
                    await self.record(item, error: nil)
                } catch {
                    await self.record(item, error: error.localizedDescription)
                }
            }
        }
    }

    func record(_ item: Worktree, error: String?) {
        guard var result = removal, result.current?.id == item.id else { return }
        if let error { result.skipped.append(item.id + " · " + error) }
        else { result.removed.insert(item.id) }
        result.stage = "Preparing next worktree"
        if result.finished {
            rows.removeAll { result.removed.contains($0.id) }
            selected = []
            message = result.summary
            busy = false
        }
        removal = result
    }
}

struct CleanupView: View {
    @ObservedObject var model: CleanupModel
    @ObservedObject var agents: AgentStore
    @ObservedObject var resources: ResourceStore
    let query: String
    @State private var project: String?
    @State private var filter: Worktree.Status?
    @State private var expanded = Set<String>()
    @State private var pending: RemovalBatch?

    private struct RemovalBatch: Identifiable {
        let id = UUID()
        let items: [Worktree]
    }

    private func status(_ item: Worktree) -> Worktree.Status {
        model.kept.contains(item.id) ? .protected : item.status
    }

    private var matched: [Worktree] {
        model.rows.filter { query.isEmpty || ($0.repo.path + " " + $0.id + " " + $0.branch + " " + $0.explanation).localizedStandardContains(query) }
    }

    private var scoped: [Worktree] { matched.filter { project == nil || $0.repo.path == project } }

    private var eligible: Set<String> {
        CleanupSelection.eligible(scoped, kept: model.kept, filter: filter)
    }

    private var batch: [Worktree] {
        model.rows.filter { model.selected.contains($0.id) && status($0) == .ready }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let progress = model.progress { ProgressView(value: progress).progressViewStyle(.linear).tint(Pulse.mint) }
            GeometryReader { viewport in
                ScrollView {
                    VStack(spacing: 0) {
                        RuntimeCleanupView(store: resources.runtimes)
                        if !matched.isEmpty {
                            ProjectStorageChart(storage: CleanupStorage(matched), project: $project)
                            filters.padding(.vertical, 14)
                        }
                        if !resources.survivors.isEmpty { processes }
                        if scoped.contains(where: { filter == nil || status($0) == filter }) {
                            worktreeRows
                        } else {
                            CleanupEmptyState(filter: filter, searching: !query.isEmpty, hasRows: !model.rows.isEmpty,
                                              loading: model.busy ? model.message : nil)
                        }
                    }.frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                }
            }
            Divider()
            actions
        }
        .onAppear { if !model.started { model.scan(agents: agents) } }
        .onChange(of: query) { _, _ in project = nil; filter = nil }
        .onChange(of: model.progress) { _, value in
            if value == 0 { project = nil; filter = nil; expanded = [] }
        }
        .sheet(item: $pending, onDismiss: { model.removal = nil }) { review in
            CleanupSheet(model: model, agents: agents, items: review.items)
        }
        .onChange(of: model.removal?.finished) { _, finished in
            if finished == true, let project, !model.rows.contains(where: { $0.repo.path == project }) {
                self.project = nil
            }
        }
    }

    private var worktreeRows: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Worktree.Status.allCases, id: \.self) { state in
                if filter == nil || filter == state {
                    let group = scoped.filter { status($0) == state }.sorted {
                        ($0.bytes ?? -1) == ($1.bytes ?? -1) ? $0.id < $1.id : ($0.bytes ?? -1) > ($1.bytes ?? -1)
                    }
                    ForEach(group) { item in
                        Divider()
                        row(item)
                    }
                }
            }
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Cleanup").font(.system(size: 22, weight: .semibold)).tracking(-0.4)
                HStack(spacing: 6) {
                    Text(model.message).lineLimit(2).help(model.message)
                    if let date = model.scannedAt, !model.busy {
                        Text("· \(date.formatted(date: .omitted, time: .shortened))")
                    }
                    if let free = resources.snapshot?.metrics.diskFreeBytes {
                        Text("· \(free / 1_000_000_000) GB free on home volume")
                    }
                }.font(.callout).foregroundStyle(ActivityPalette.secondary)
            }
            Spacer()
            Button { model.choose(agents: agents) } label: { Label("Repository", systemImage: "plus") }
                .help("Add a repository")
            Button { model.scan(agents: agents) } label: {
                Label(model.busy ? "Working…" : "Rescan", systemImage: "arrow.clockwise")
            }
        }.buttonStyle(DashboardButton(height: 36)).disabled(model.busy).padding(.vertical, 16)
    }

    private var filters: some View {
        HStack(spacing: 12) {
            ForEach(Worktree.Status.allCases, id: \.self) { state in
                let items = scoped.filter { status($0) == state }
                Button { filter = filter == state ? nil : state } label: {
                    CleanupFilter(state: state, items: items, active: filter == state)
                }.buttonStyle(.plain)
                    .help("Filter by \(state.rawValue). Click again to clear.")
                    .accessibilityAddTraits(filter == state ? .isSelected : [])
            }
        }
    }

    private var actions: some View {
        let visibleIDs = eligible
        let allSelected = !visibleIDs.isEmpty && visibleIDs.isSubset(of: model.selected)
        let total = batch.compactMap(\.bytes).reduce(0,+)
        return HStack(spacing: 10) {
            Button {
                if allSelected { model.selected.subtract(visibleIDs) }
                else { model.selected.formUnion(visibleIDs) }
            } label: {
                Label(allSelected ? "Deselect visible" : "Select all eligible (\(visibleIDs.count))",
                      systemImage: allSelected ? "minus.square" : "checkmark.square")
            }.disabled(visibleIDs.isEmpty || model.busy)
                .help("Select all eligible worktrees in the current results")
            Button {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: WorktreeCleanup().backupRoot.path)
            } label: { Image(systemName: "folder").frame(width: 16) }
                .buttonStyle(DashboardButton(padding: 14))
                .help("Open backups").accessibilityLabel("Open backups")
            if project != nil || filter != nil {
                Button("Clear filters") { project = nil; filter = nil }.buttonStyle(DashboardButton(padding: 12))
            }
            Spacer(minLength: 0)
            if !batch.isEmpty {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(CleanupStorage.size(total)).font(.headline.monospacedDigit())
                    let hidden = model.selected.subtracting(visibleIDs).count
                    Text(hidden > 0 ? "\(hidden) outside filters" : "\(batch.count) selected").font(.caption).foregroundStyle(.secondary)
                }
                Button { model.selected = [] } label: { Image(systemName: "xmark").frame(width: 16) }
                    .buttonStyle(DashboardButton(padding: 14)).help("Clear selection").accessibilityLabel("Clear selection")
            }
            Button { pending = RemovalBatch(items: batch) } label: {
                HStack { Text(batch.isEmpty ? "Review selection" : "Review \(batch.count)"); Image(systemName: "arrow.right") }
            }.buttonStyle(DashboardButton(tint: Neon.violet)).disabled(batch.isEmpty || model.busy)
        }.buttonStyle(DashboardButton()).padding(.vertical, 14)
    }

    private var processes: some View {
        DisclosureGroup("Processes to review · \(resources.survivors.count)") {
            ForEach(resources.survivors, id: \.self) { Text($0).textSelection(.enabled) }
            Button("Open Activity Monitor") {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Activity Monitor.app"))
            }
        }.padding(.vertical, 10).foregroundStyle(Pulse.gold)
    }

    private func row(_ item: Worktree) -> some View {
        let kept = model.kept.contains(item.id)
        let state = status(item)
        let open = expanded.contains(item.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Toggle("Select \(item.branch)", isOn: Binding(get: { model.selected.contains(item.id) }, set: { selected in
                    if selected { model.selected.insert(item.id) } else { model.selected.remove(item.id) }
                })).labelsHidden().disabled(state != .ready || model.busy)
                Button {
                    if open { expanded.remove(item.id) } else { expanded.insert(item.id) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.repo.lastPathComponent + "  /  " + (item.branch.isEmpty ? item.folder.lastPathComponent : item.branch))
                                .fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                            HStack(spacing: 5) {
                                Label(state.rawValue, systemImage: state.symbol).foregroundStyle(state.tint)
                                if state == .ready, let count = item.ignoredEntries, count > 0 {
                                    Image(systemName: "archivebox").foregroundStyle(Pulse.gold).help("\(count) ignored entries")
                                }
                                Text("· " + (kept ? "Kept manually" : item.explanation))
                                    .foregroundStyle(ActivityPalette.secondary).lineLimit(1).truncationMode(.middle)
                            }.font(.system(size: 12))
                        }
                        Spacer(minLength: 2)
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(item.bytes.map(CleanupStorage.size) ?? "—").monospacedDigit().fontWeight(.semibold)
                            if let date = item.changed { Text(date, style: .relative).font(.caption).foregroundStyle(.secondary) }
                        }
                        HStack(spacing: 4) {
                            Text(open ? "Hide" : "Why?")
                            Image(systemName: open ? "chevron.up" : "chevron.down").font(.caption2)
                        }.foregroundStyle(ActivityPalette.cpu).frame(width: 54)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).help(item.id)
                Menu {
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.folder]) }
                    Button(kept ? "Remove protection" : "Keep this worktree") {
                        if kept { model.kept.remove(item.id) }
                        else { model.kept.insert(item.id); model.selected.remove(item.id) }
                    }.disabled(model.busy)
                } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if open {
                Text(item.id).font(.caption.monospaced()).textSelection(.enabled).padding(.leading, 28)
                WorktreeEvidence(item: item, kept: kept).padding(.leading, 28)
            }
        }.padding(.vertical, 12)
    }
}

struct WorktreeEvidence: View {
    let item: Worktree
    let kept: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if kept || item.status != .ready {
                Label(kept ? "You marked this checkout to keep." : item.reason, systemImage: "lock")
                    .foregroundStyle(Pulse.gold)
            }
            if let date = item.changed {
                Label("Last detected change · " + date.formatted(date: .abbreviated, time: .standard), systemImage: "clock")
            }
            ForEach(item.checks, id: \.self) { check in
                Label { Text(check) } icon: { Image(systemName: "checkmark.circle").foregroundStyle(Pulse.mint) }
            }
            if let count = item.ignoredEntries {
                Label(count == 0 ? "No ignored entries detected." : "\(count) ignored files or directories outside Git history. Removed with this checkout unless backed up.",
                      systemImage: "archivebox").foregroundStyle(count > 0 ? Pulse.gold : ActivityPalette.secondary)
            }
            if !kept && item.status == .ready {
                Divider()
                Text("NotchBot rechecks the queue, sessions and open files before removal. ZIP backups are optional. The branch stays in Git.")
                    .foregroundStyle(ActivityPalette.secondary)
            }
        }.font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(.white.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
    }
}
