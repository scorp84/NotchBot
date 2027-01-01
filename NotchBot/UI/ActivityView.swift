import SwiftUI
import ResourceCore

struct ActivityView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var resources: ResourceStore
    let compact: Bool
    let onHeight: (CGFloat) -> Void
    let onQueue: () -> Void
    let onJob: (UUID) -> Void
    var onCleanup: () -> Void = {}
    var searchText = ""

    @State private var showsRecentSessions = false

    private var divider: some View { Rectangle().fill(ActivityPalette.divider).frame(height: 1) }
    private var query: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                if !compact { macHeader.padding(.bottom, 20) }
                ActivityMetricsView(
                    metrics: resources.snapshot?.metrics, history: resources.history, compact: compact
                )
                .padding(.top, compact ? 8 : 0)
                RuntimeSuggestionRow(store: resources.runtimes, review: onCleanup)
                ForEach(Array(resources.alerts.prefix(compact ? 1 : 20).enumerated()), id: \.offset) { _, alert in
                    Label(alert, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Pulse.gold).font(.caption).padding(.top, 8)
                }
                if let error = resources.readError {
                    Label("Resource readings unavailable", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 12))
                        .foregroundStyle(ActivityPalette.queued)
                        .padding(.top, 8)
                        .help(error)
                }
                divider.padding(.top, compact ? 17 : 18)
                projects
            }
            .padding(.bottom, compact ? 12 : 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                if compact { onHeight(height) }
            }
        }
        .scrollIndicators(.automatic)
        .foregroundStyle(.white)
    }

    private var macHeader: some View {
        HStack(spacing: 10) {
            Text(ActivityMac.name)
                .font(.system(size: 22, weight: .semibold))
                .tracking(-0.45)
                .lineLimit(1)
                .layoutPriority(1)
            Text([ActivityMac.subtitle, "Last 5 min"].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(ActivityPalette.secondary)
                .lineLimit(1)
            Spacer(minLength: 10)
            QueuePolicyLabel(resources: resources)
        }
        .padding(.top, 22)
    }

    private var projects: some View {
        let allSessions = store.sessions
        let active = allSessions.filter { $0.state == .working || $0.state == .waiting }
        let recent = allSessions.filter { $0.state != .working && $0.state != .waiting }
        let links = resources.snapshot.map { ActivityJobLink.links(for: $0.queue, metrics: $0.metrics, sessions: allSessions) } ?? []
        let linked = Dictionary(grouping: links.compactMap { link in
            link.sessionID.map { (id: $0, link: link) }
        }, by: \.id).mapValues { $0.map(\.link) }
        let unrelated = links.filter { $0.sessionID == nil }
        let visibleActive = active.filter { session in
            matches(session) || linked[session.id, default: []].contains { matches($0.job) }
        }
        let visibleRecent = recent.filter { matches($0) }
        let visibleQueue = unrelated.filter { matches($0.job) }
        let hasResults = !visibleActive.isEmpty || !visibleRecent.isEmpty || !visibleQueue.isEmpty

        return LazyVStack(alignment: .leading, spacing: 0) {
            if !compact {
                columnHeaders
                    .padding(.top, 20)
                    .padding(.bottom, 7)
            }
            ForEach(visibleActive) { session in
                let jobs = linked[session.id, default: []]
                sessionGroup(
                    session, jobs: jobs, visibleJobs: matches(session) ? jobs : jobs.filter { matches($0.job) },
                    showRule: !compact && session.id != visibleActive.last?.id
                )
            }
            if !hasResults || (active.isEmpty && query.isEmpty) {
                Text(query.isEmpty ? "No active agent sessions" : "No matching activity")
                    .font(.system(size: 12))
                    .foregroundStyle(ActivityPalette.secondary)
                    .frame(maxWidth: .infinity, minHeight: 55)
            }
            if !visibleQueue.isEmpty {
                Text("Other queue jobs")
                    .font(.system(size: 13, weight: .semibold))
                    .padding(.top, 14)
                    .padding(.bottom, 5)
                ForEach(visibleQueue) { link in jobRow(link, branched: false) }
            }
            if !visibleRecent.isEmpty {
                recentSessions(visibleRecent, expand: active.isEmpty || !query.isEmpty)
            }
            if query.isEmpty, !store.grokBuildConnected || !store.claudeConnected { connections }
        }
    }

    private var columnHeaders: some View {
        HStack(spacing: 14) {
            Text("Active projects")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
            Spacer(minLength: 0)
            Text("CPU").frame(width: 65, alignment: .trailing)
            Text("RAM").frame(width: 85, alignment: .trailing)
            Text("Elapsed").frame(width: 77, alignment: .trailing)
            Color.clear.frame(width: 12, height: 1)
        }
        .font(.system(size: 12))
        .foregroundStyle(ActivityPalette.secondary)
        .accessibilityElement(children: .combine)
    }

    private func sessionGroup(
        _ session: AgentSession, jobs: [ActivityJobLink], visibleJobs: [ActivityJobLink], showRule: Bool
    ) -> some View {
        VStack(spacing: 0) {
            sessionRow(session, jobTotals: compact ? nil : ActivityJobTotals(
                jobs: jobs, readings: resources.jobUsage, session: resources.sessionUsage[session.id]
            ))
            ForEach(visibleJobs) { link in jobRow(link, branched: true) }
        }
        .padding(.top, compact ? 11 : 9)
        .padding(.bottom, compact ? 9 : 12)
        .overlay(alignment: .bottom) {
            if showRule { divider }
        }
    }

    private func sessionRow(_ session: AgentSession, jobTotals: ActivityJobTotals? = nil) -> some View {
        let detail = detail(for: session)
        let needsTitle = store.sessions.contains { other in
            other.id != session.id && other.harness == session.harness
                && other.project.compare(session.project, options: .caseInsensitive) == .orderedSame
        }
        return Button {
            AppLauncher.focus(session)
        } label: {
            HStack(spacing: compact ? 12 : 14) {
                HarnessIcon(harness: session.harness, state: session.state == .working ? .idle : session.state, size: 24)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 7) {
                        Text(session.project)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(session.state == .idle ? ActivityPalette.secondary : .white)
                        Text(session.harness.displayName)
                            .font(.system(size: 12))
                            .foregroundStyle(ActivityPalette.muted)
                            .fixedSize()
                        if session.helpers > 0 {
                            Text("+\(session.helpers) \(session.helpers == 1 ? "helper" : "helpers")")
                                .font(.system(size: 11))
                                .foregroundStyle(ActivityPalette.secondary)
                                .fixedSize()
                        }
                    }
                    if needsTitle, !session.title.isEmpty, session.title != session.project {
                        Text(session.title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(ActivityPalette.secondary)
                    }
                    Text(detail)
                        .font(.system(size: 13, design: detail.hasPrefix("$ ") ? .monospaced : .default))
                        .foregroundStyle(session.state == .failed ? AgentState.failed.color : ActivityPalette.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    Text(QueueDisplay.percent(jobTotals?.cpu))
                        .foregroundStyle(jobTotals?.cpu == nil ? ActivityPalette.muted : .white)
                        .frame(width: 65, alignment: .trailing)
                        .accessibilityLabel("CPU \(jobTotals?.cpu == nil ? "unavailable" : QueueDisplay.percent(jobTotals?.cpu))")
                    Text(QueueDisplay.memory(jobTotals?.memoryBytes))
                        .foregroundStyle(jobTotals?.memoryBytes == nil ? ActivityPalette.muted : .white)
                        .frame(width: 85, alignment: .trailing)
                        .accessibilityLabel("RAM \(jobTotals?.memoryBytes == nil ? "unavailable" : QueueDisplay.memory(jobTotals?.memoryBytes))")
                }
                sessionStatus(session)
                    .frame(minWidth: compact ? nil : 77, alignment: .trailing)
                if !compact {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(ActivityPalette.muted)
                        .frame(width: 12)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .frame(minHeight: 43)
            .contentShape(Rectangle())
        }
        .buttonStyle(ActivityRowStyle())
        .help(sessionHelp(session, totals: jobTotals))
    }

    private func detail(for session: AgentSession) -> String {
        switch session.state {
        case .working:
            session.activity ?? (session.title == session.project ? "Working" : session.title)
        case .waiting:
            session.activity ?? "Waiting for input"
        case .done:
            session.lastTurnDuration.map { "Finished in \(Fmt.friendly($0))" } ?? "Finished"
        case .failed:
            session.activity ?? "Stopped with an error"
        case .idle:
            "Idle"
        }
    }

    private func sessionStatus(_ session: AgentSession) -> some View {
        let elapsed = session.workingSince.map { QueueDisplay.elapsed(since: $0, now: store.now) }
        let since = session.finishedAt.map { Fmt.ago(store.now.timeIntervalSince($0)) }
        return VStack(alignment: .trailing, spacing: 4) {
            switch session.state {
            case .working:
                Text(elapsed ?? "—")
            case .waiting:
                Text("Needs input").foregroundStyle(ActivityPalette.queued)
                if let elapsed { Text(elapsed).font(.system(size: 11).monospacedDigit()) }
            case .done, .failed:
                if let since { Text(since) }
            case .idle:
                Text(Fmt.ago(store.now.timeIntervalSince(session.lastActivity)))
            }
        }
        .font(.system(size: 12).monospacedDigit())
        .foregroundStyle(ActivityPalette.secondary)
        .fixedSize()
    }

    private func sessionHelp(_ session: AgentSession, totals: ActivityJobTotals?) -> String {
        let open = "Open \(session.title) in \(session.harness.displayName)"
        guard !compact else { return open }
        let resources: String
        if totals?.includesSession == true {
            resources = "CPU and RAM include the session process and linked local jobs"
        } else if totals != nil {
            resources = "CPU and RAM show measured usage of linked queue jobs"
        } else {
            resources = "No dedicated process or uniquely attributable job measurements"
        }
        return "\(open)\n\(resources)"
    }

    private func jobRow(_ link: ActivityJobLink, branched: Bool) -> some View {
        let waiting = link.position != nil
        let tint = waiting ? ActivityPalette.queued : ActivityPalette.memory
        let usage = resources.jobUsage[link.id]
        let status = jobStatus(link)
        let explanation = jobDetail(link, usage: usage, branched: branched)
        let info = [link.job.title, status, explanation, usage?.gpu.map { "GPU \($0.rawValue.lowercased())" }]
            .compactMap { $0 }.joined(separator: " · ")

        return Button {
            if waiting { onQueue() } else { onJob(link.id) }
        } label: {
            HStack(spacing: 8) {
                if branched {
                    ActivityBranch()
                        .stroke(ActivityPalette.divider, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .frame(width: 16, height: 18)
                        .padding(.leading, 11)
                        .accessibilityHidden(true)
                }
                ApplicationIcon(process: usage?.mainProcess, bundleID: link.job.applicationBundleID,
                                size: compact ? 17 : 19) {
                    Image(systemName: waiting ? "clock" : "play")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tint)
                }
                if branched {
                    Text(link.job.title)
                        .fontWeight(.medium)
                        .layoutPriority(1)
                    if let explanation {
                        Text(explanation).foregroundStyle(ActivityPalette.secondary)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(link.job.title).fontWeight(.medium)
                        if let explanation {
                            Text(explanation).foregroundStyle(ActivityPalette.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
                Spacer(minLength: 4)
                Text(status)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundStyle(tint)
                    .fixedSize()
            }
            .font(.system(size: 12))
            .lineLimit(1)
            .frame(minHeight: branched ? 22 : 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(ActivityRowStyle())
        .help(info)
        .accessibilityLabel(info)
    }

    private func jobStatus(_ link: ActivityJobLink) -> String {
        if let position = link.position { return "Queued · #\(position)" }
        if link.job.cancelRequested { return "Stopping" }
        return link.job.startedAt.map {
            "Running · \(QueueDisplay.elapsed(since: $0, now: store.now))"
        } ?? "Running"
    }

    private func jobDetail(_ link: ActivityJobLink, usage: JobUsage?, branched: Bool) -> String? {
        if !branched {
            let owner = [link.job.project, link.job.agentDisplayName].filter { !$0.isEmpty }.joined(separator: " · ")
            let attribution = link.ambiguous ? "Multiple matching sessions" : "No matching active session"
            let reason = link.reason == QueueState.peakBusyReason
                ? resources.snapshot?.queue.running.first(where: { $0.kind.peak }).map { "After " + $0.title }
                : link.reason
            return [reason, owner.isEmpty ? nil : owner, attribution].compactMap { $0 }.joined(separator: " · ")
        }
        if link.position != nil {
            if link.reason == QueueState.peakBusyReason,
               let active = resources.snapshot?.queue.running.first(where: { $0.kind.peak }) {
                return "After " + active.title
            }
            return link.reason ?? "Waiting for a slot"
        }
        guard !compact, let count = usage?.processes.count, count > 0 else { return nil }
        return "\(count) \(count == 1 ? "process" : "processes")"
    }

    @ViewBuilder private func recentSessions(_ sessions: [AgentSession], expand: Bool) -> some View {
        if expand {
            Text("Recent sessions")
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 14)
                .padding(.bottom, 5)
        } else {
            Button {
                showsRecentSessions.toggle()
            } label: {
                Label("Recent sessions (\(sessions.count))",
                      systemImage: showsRecentSessions ? "chevron.down" : "chevron.right")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ActivityPalette.secondary)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.plain)
            .padding(.top, 5)
        }
        if expand || showsRecentSessions {
            ForEach(sessions) { session in sessionRow(session) }
        }
    }

    private var connections: some View {
        HStack(spacing: 14) {
            if !store.grokBuildConnected {
                Button("Connect Grok Build…") { store.connectGrokBuild() }
                    .help("Adds NotchBot's hook bridge to ~/.cursor/hooks.json (a backup is saved first)")
            }
            if !store.claudeConnected {
                Button("Show Claude approvals…") { store.connectClaude() }
                    .help("Adds a Notification hook to ~/.claude/settings.json (a backup is saved first)")
            }
        }
        .buttonStyle(.link)
        .font(.system(size: 12, weight: .medium))
        .padding(.top, 10)
    }

    private func matches(_ session: AgentSession) -> Bool {
        matches([session.project, session.title, session.harness.displayName, session.activity ?? ""])
    }

    private func matches(_ job: ResourceJob) -> Bool {
        matches([job.project, job.title, job.agent, job.agentDisplayName])
    }

    private func matches(_ fields: [String]) -> Bool {
        query.isEmpty || fields.contains { $0.localizedStandardContains(query) }
    }
}

private enum ActivityMac {
    static let name = Host.current().localizedName.flatMap { $0.isEmpty ? nil : $0 } ?? "This Mac"
    static let subtitle: String? = {
        var size = 0
        guard sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var bytes = [CChar](repeating: 0, count: size)
        guard sysctlbyname("machdep.cpu.brand_string", &bytes, &size, nil, 0) == 0 else { return nil }
        let chip = String(cString: bytes).replacingOccurrences(of: "Apple ", with: "")
        return name.localizedCaseInsensitiveContains(chip) ? nil : chip
    }()
}

private struct ActivityBranch: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: rect.midY - 5))
            path.addQuadCurve(to: CGPoint(x: 6, y: rect.midY + 2), control: CGPoint(x: 0, y: rect.midY + 2))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY + 2))
        }
    }
}

private struct ActivityRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(Highlight(pressed: configuration.isPressed))
    }

    private struct Highlight: ViewModifier {
        let pressed: Bool
        @State private var hovered = false
        func body(content: Content) -> some View {
            content
                .background(.white.opacity(pressed ? 0.11 : hovered ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 6))
                .onHover { hovered = $0 }
        }
    }
}

private struct RuntimeSuggestionRow: View {
    @ObservedObject var store: RuntimeStore
    let review: () -> Void
    var body: some View {
        if let item = store.suggestion { DeviceSuggestion(item: item, review: review).padding(.top, 10) }
    }
}
