import SwiftUI

/// Everything drawn in and around the notch.
///
/// One black `NotchShape` morphs between the collapsed, peek and expanded sizes.
/// Each state's content is laid out at its final size and revealed by the shape's
/// clip, so nothing reflows mid-animation.
struct NotchContentView: View {
    @ObservedObject var viewModel: NotchViewModel
    @ObservedObject var store: AgentStore
    @ObservedObject var resources: ResourceStore
    var onSelect: (NotchTab) -> Void
    var onHeight: (CGFloat, NotchTab) -> Void
    var onDashboard: (DashboardTab, UUID?) -> Void
    var onOpenSettings: () -> Void

    private var mode: NotchMode { viewModel.mode }
    private var shape: NotchShape { mode.shape }

    var body: some View {
        let size = viewModel.shapeSize
        ZStack(alignment: .top) {
            shape
                .fill(Color.black)
                .shadow(color: .black.opacity(mode == .collapsed ? 0 : 0.45), radius: 14, y: 6)

            ZStack(alignment: .top) {
                if mode == .collapsed {
                    CollapsedView(store: store, resources: resources, notchWidth: viewModel.notchWidth)
                        .frame(width: size.width, height: viewModel.notchHeight)
                        .transition(.reveal(delay: 0.12))
                }
                if mode == .peek, let item = viewModel.devicePeek {
                    DeviceSuggestion(item: item) { onDashboard(.cleanup, nil) }
                        .padding(.top, viewModel.notchHeight + 4)
                        .padding(.horizontal, 26)
                        .frame(width: size.width, alignment: .top)
                }
                if mode == .peek, let peek = viewModel.peek {
                    PeekView(event: peek)
                        .padding(.top, viewModel.notchHeight + 4)
                        .padding(.horizontal, 26)
                        .frame(width: size.width, alignment: .top)
                        .transition(.reveal(delay: 0.08))
                }
                if mode == .expanded {
                    VStack(spacing: 0) {
                        navigation.frame(height: max(42, viewModel.notchHeight))
                        if viewModel.tab == .agents {
                            ActivityView(store: store, resources: resources, compact: true,
                                         onHeight: { onHeight($0, .agents) },
                                         onQueue: { onSelect(.resources) },
                                         onJob: { onDashboard(.queue, $0) }, onCleanup: { onDashboard(.cleanup, nil) })
                        } else {
                            ResourceManagerView(store: resources, compact: true,
                                                onHeight: { onHeight($0, .resources) })
                        }
                        footer
                    }
                    .padding(.top, viewModel.headerOffset)
                    .padding(.horizontal, 23)
                    .background(LinearGradient(colors: [.black, Color(white: 0.055)],
                                               startPoint: .top, endPoint: .bottom))
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .transition(.reveal(delay: 0.1))
                }
            }
            .frame(width: size.width, height: size.height, alignment: .top)
            .clipShape(shape)
        }
        .frame(width: size.width, height: size.height)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.colorScheme, .dark)
        .task { await resources.runtimes.poll() }
        .task(id: mode == .expanded || resources.dashboardVisible) {
            await resources.poll(detailed: mode == .expanded || resources.dashboardVisible)
        }
    }

    private var navigation: some View {
        HStack(spacing: 0) {
            if viewModel.tab == .agents {
                ActivitySignal(store: store)
                Spacer()
                Button { onSelect(.resources) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "line.3.horizontal.decrease")
                        Text(queueText)
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium))
                    }
                    .foregroundStyle(queueHighlighted ? Pulse.gold : .white.opacity(0.82))
                    .padding(.horizontal, 10)
                    .frame(height: 27)
                    .background((queueHighlighted ? Pulse.gold : .white).opacity(0.09),
                                in: RoundedRectangle(cornerRadius: 8))
                }
                .help("Manage waiting jobs in the notch")
            } else {
                Button { onSelect(.agents) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.left").font(.system(size: 11, weight: .semibold))
                        Text("Activity")
                        if !store.waiting.isEmpty {
                            Image(systemName: "bell.fill").foregroundStyle(Pulse.gold)
                        }
                    }
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                Spacer()
                QueuePauseButton(store: resources)
            }
        }
        .font(.system(size: 13, weight: .medium).monospacedDigit())
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.86))
    }

    private var queueHighlighted: Bool {
        guard let queue = resources.snapshot?.queue else { return resources.readError != nil }
        return queue.paused || !queue.waiting.isEmpty
    }

    private var queueText: String {
        guard let queue = resources.snapshot?.queue else { return "Queue" }
        if queue.paused { return queue.waiting.isEmpty ? "Paused" : "\(queue.waiting.count) paused" }
        if !queue.waiting.isEmpty { return "\(queue.waiting.count) queued" }
        return "Queue"
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if viewModel.tab == .resources {
                if resources.undoLabel != nil {
                    QueueUndoLabel(resources: resources)
                } else {
                    Label("\(store.working.count) \(store.working.count == 1 ? "agent" : "agents") working", systemImage: "checkmark.shield")
                        .foregroundStyle(.secondary)
                }
            } else {
                QueuePolicyLabel(resources: resources)
            }
            Spacer(minLength: 4)
            SettingsButton(action: onOpenSettings)
            Button { onDashboard(viewModel.tab == .resources ? .queue : .activity, nil) } label: {
                HStack(spacing: 7) { Text("Dashboard"); Image(systemName: "arrow.up.right") }
                    .font(.system(size: 13, weight: .medium))
                    .frame(height: 32)
                    .contentShape(Rectangle())
            }
            .help("Open the dashboard")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .frame(height: NotchWindow.footerHeight)
        .overlay(alignment: .top) { Divider() }
    }
}

private extension AnyTransition {
    /// Content fades in once the shape has mostly opened, and leaves quickly so the
    /// shrinking shape never squeezes it.
    static func reveal(delay: Double) -> AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(y: -4)).animation(.easeOut(duration: 0.22).delay(delay)),
            removal: .opacity.animation(.easeIn(duration: 0.08))
        )
    }
}

// MARK: - Collapsed

private struct CollapsedView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var resources: ResourceStore
    let notchWidth: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            ActivitySignal(store: store, compact: true)
                .frame(maxWidth: .infinity)
            Color.clear.frame(width: notchWidth)
            HStack(spacing: 5) {
                if let metrics = resources.snapshot?.metrics {
                    let color = LoadLevel.usage(metrics.cpuLoad).tint
                    let pressure = LoadLevel.health(metrics.memoryPressure).tint
                    Image(systemName: "cpu").foregroundStyle(color).animateLoad(color)
                    Text(QueueDisplay.percent(metrics.cpuLoad)).foregroundStyle(color).animateLoad(color)
                    Circle().fill(pressure).frame(width: 5, height: 5).animateLoad(pressure)
                        .accessibilityLabel("Memory pressure \(metrics.memoryPressure)")
                } else if resources.readError != nil {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(Pulse.gold)
                        .accessibilityLabel("Resource data unavailable")
                } else {
                    Text("–").foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11, weight: .semibold).monospacedDigit())
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .background(.black)
    }
}

private struct ActivitySignal: View {
    @ObservedObject var store: AgentStore
    var compact = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: compact ? 6 : 8) {
            if !store.waiting.isEmpty {
                Image(systemName: "bell.fill")
                Text(compact ? "\(store.waiting.count)" : "\(store.waiting.count) \(store.waiting.count == 1 ? "needs" : "need") input")
            } else if compact, let recent = store.justFinished {
                Image(systemName: recent.state == .failed ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(recent.state.color)
                    .accessibilityLabel(recent.state.label)
            } else if !store.working.isEmpty {
                if reduceMotion {
                    Image(systemName: "waveform").foregroundStyle(Pulse.coral)
                } else {
                    WorkWave(colors: [Pulse.coral], bars: 6, height: compact ? 15 : 17)
                }
                Text(compact ? "\(store.working.count)" : "\(store.working.count) working")
            } else if !store.failed.isEmpty {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(AgentState.failed.color)
                Text(compact ? "\(store.failed.count)" : "\(store.failed.count) failed")
            } else {
                Image(systemName: "waveform").foregroundStyle(.secondary)
                if !compact { Text("All quiet") }
            }
        }
        .foregroundStyle(store.waiting.isEmpty ? Color.white : Pulse.gold)
        .font(.system(size: compact ? 12 : 13, weight: .semibold).monospacedDigit())
        .lineLimit(1)
    }
}

// MARK: - Peek

private struct PeekView: View {
    let event: PeekEvent

    private var finished: Bool { event.kind == .finished }
    private var s: AgentSession { event.session }

    private var state: AgentState {
        switch event.kind {
        case .finished: return .done
        case .needsInput: return .waiting
        case .failed: return .failed
        }
    }

    private var headline: String {
        switch event.kind {
        case .finished: return "\(s.harness.displayName) finished"
        case .needsInput: return "\(s.harness.displayName) needs input"
        case .failed: return "\(s.harness.displayName) stopped with an error"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HarnessIcon(harness: s.harness, state: state, size: 32)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Image(systemName: finished ? "checkmark" : "exclamationmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundColor(state.color)
                    Text(headline)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.white)
                }
                // For errors and approvals the message matters more than the title.
                Text(event.kind == .finished ? s.title : (s.activity ?? s.title))
                    .font(.system(size: 11))
                    .foregroundColor(.white.opacity(0.55))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if finished, let took = s.lastTurnDuration {
                Text(Fmt.friendly(took))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundColor(.white.opacity(0.4))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { AppLauncher.focus(s) }
    }
}

/// Gear in the tray. The status item can sit under the notch wings, so this
/// is the way into sounds, peek, launch-at-login and quit.
private struct SettingsButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: handleOpenSettings) {
            Image(systemName: "gearshape")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(hovering ? 0.95 : 0.45))
                .frame(width: 22, height: 22)
                .background(Circle().fill(.white.opacity(hovering ? 0.1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("NotchBot settings")
        .accessibilityLabel("NotchBot settings")
    }

    private func handleOpenSettings() { action() }
}
