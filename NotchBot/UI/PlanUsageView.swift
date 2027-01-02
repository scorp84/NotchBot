import SwiftUI
import ResourceCore

struct PlanUsageView: View {
    @ObservedObject var store: AgentStore
    @ObservedObject var resources: ResourceStore
    let searchText: String

    private var providers: [Harness] {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return [Harness.codex, .claude, .grokBuild].filter { provider in
            term.isEmpty || provider.displayName.localizedStandardContains(term) ||
            store.plans.contains { plan in
                plan.harness == provider && (plan.note?.localizedStandardContains(term) == true ||
                plan.windows.contains { $0.displayLabel.localizedStandardContains(term) })
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let queue = resources.snapshot?.queue {
                    let recent = queue.jobs.filter {
                        $0.state.terminal && (searchText.isEmpty || $0.project.localizedStandardContains(searchText))
                    }.sorted { ($0.finishedAt ?? .distantPast) > ($1.finishedAt ?? .distantPast) }
                    if !recent.isEmpty {
                        Text("Queue performance").font(.title2.bold()).padding(.top, 22)
                        QueuePerformanceView(jobs: recent)
                            .padding(.vertical, 10)
                    }
                    let measured = recent.filter { $0.peakBytes != nil && $0.state == .completed }
                    if !measured.isEmpty {
                        Text("Memory budgets").font(.title2.bold()).padding(.top, 14)
                        Text("Measured peak vs. the budget at launch · latest forecast on the right")
                            .foregroundStyle(.secondary).padding(.vertical, 8)
                        VStack(spacing: 12) {
                            ForEach(measured.prefix(8)) { job in
                                BudgetMeter(job: job, budget: queue.budget(for: job))
                            }
                        }.padding(16).smokedPanel()
                    }
                }
                Text("Plan usage")
                    .font(.system(size: 23, weight: .semibold))
                    .tracking(-0.65)
                    .padding(.top, 24)
                Text("Usage across your active plans")
                    .foregroundStyle(.secondary)
                    .padding(.top, 7).padding(.bottom, 24)
                if providers.isEmpty {
                    Text("No matching plans").foregroundStyle(.secondary)
                }
                ForEach(providers) { harness in
                    Divider()
                    provider(harness, plan: store.plans.first { $0.harness == harness }?.live(now: store.now))
                        .padding(.vertical, 22)
                }
            }
            .font(.system(size: 13))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func provider(_ harness: Harness, plan: PlanUsage?) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                HarnessIcon(harness: harness, size: 25)
                Text(harness == .claude ? "Claude Code" : harness.displayName)
                    .font(.system(size: 17, weight: .semibold))
                if let note = plan?.note {
                    Text(note).lineLimit(1).foregroundStyle(.secondary).help(note)
                }
                Spacer()
                if let plan {
                    Text("Updated \(Fmt.ago(store.now.timeIntervalSince(plan.asOf)))")
                        .help(plan.asOf.formatted())
                        .foregroundStyle(.secondary)
                } else {
                    Text("No local usage data").foregroundStyle(.secondary)
                }
            }
            if let plan {
                let windows = plan.windows.sorted { $0.displayOrder < $1.displayOrder }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14),
                                         count: min(2, windows.count)), spacing: 20) {
                    ForEach(Array(windows.enumerated()), id: \.offset) { _, window in
                        PlanMeter(window: window)
                    }
                }
            }
        }
    }

}

struct PlanMeter: View {
    let window: UsageWindow
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let value = min(100, max(0, window.percent))
        let color = LoadLevel.usage(value / 100).tint
        HStack(spacing: 12) {
            ZStack {
                Circle().stroke(.white.opacity(0.095), lineWidth: 4).padding(9)
                if value > 0 {
                    Circle().trim(from: 0, to: value / 100)
                        .stroke(color.opacity(hovered ? 1 : 0.82), style: StrokeStyle(lineWidth: hovered ? 5 : 4, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(9)
                }
                Text("\(Int(value.rounded()))%")
                    .font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(.primary)
            }.frame(width: 78, height: 78).accessibilityLabel("\(Int(value.rounded()))% used")
            VStack(alignment: .leading, spacing: 6) {
                Text(window.displayLabel).font(.system(size: 14, weight: .semibold))
                Text("\(100 - Int(value.rounded()))% remaining")
                    .foregroundStyle(.secondary).monospacedDigit()
                Text(window.resetsAt.map { "Resets \($0.formatted(date: .abbreviated, time: .shortened))" }
                     ?? "Reset time unavailable")
                    .font(.system(size: 12)).foregroundStyle(ActivityPalette.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .smokedPanel()
        .animateLoad(color)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovered)
        .accessibilityElement(children: .combine)
    }
}

extension UsageWindow {
    var displayOrder: Int { ["5h", "day", "week", "month", "plan"].firstIndex(of: label) ?? 5 }

    var displayLabel: String {
        switch label {
        case "5h": return "5-hour limit"
        case "day": return "Daily limit"
        case "week": return "Weekly limit"
        case "month": return "Monthly limit"
        case "plan": return "Plan limit"
        case "all": return "Total"
        case "3rd": return "Third-party models"
        default: return label.capitalized
        }
    }
}
