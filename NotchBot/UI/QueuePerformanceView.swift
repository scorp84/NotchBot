import SwiftUI
import ResourceCore

extension ResourceJob {
    var waitDetails: String {
        let intervals = (waitHistory?.seconds ?? [:]).sorted { $0.value > $1.value }
        let parts = intervals.map { "\($0.key) \(QueueDisplay.interval($0.value))" }
        return parts.isEmpty ? "No recorded wait reasons" : parts.joined(separator: " · ")
    }
}

extension QueueDisplay {
    static func interval(_ duration: Double?) -> String {
        guard let duration, duration.isFinite, duration < Double(Int.max) else { return unavailable }
        let seconds = Int(max(0, duration.rounded()))
        return seconds < 60 ? "\(seconds)s" : "\(seconds / 60)m \(seconds % 60)s"
    }
}

struct QueuePerformanceView: View {
    let jobs: [ResourceJob]

    var body: some View {
        let waits = jobs.compactMap { job in job.startedAt.map { max(0, $0.timeIntervalSince(job.submittedAt)) } }.sorted()
        let forecasts = jobs.filter { $0.forecast != nil && $0.peakBytes != nil && $0.state == .completed }
        let missed = forecasts.filter { Double($0.peakBytes ?? 0) > Double($0.admittedGiB ?? 0) * 1_073_741_824 }
        let count = jobs.count == 1 ? "1 recent job" : "\(jobs.count) recent jobs"
        let timeouts = jobs.filter { $0.endReason == "Wait timeout" }.count
        let rehearsals = jobs.filter(\.observedDeviceOpportunity).count
        let stress = jobs.filter { $0.observation?.stressed == true }.count
        let pairs = jobs.filter { $0.overlapped == true }
        let middle = waits.count / 2
        let median = waits.isEmpty ? nil : (waits[middle] + waits[(waits.count - 1) / 2]) / 2
        let p90 = waits.isEmpty ? nil : waits[Int(ceil(Double(waits.count) * 0.9)) - 1]
        VStack(alignment: .leading, spacing: 6) {
            Text("\(count) · \(waits.count) started · \(timeouts) timed out")
            Text("Wait   \(QueueDisplay.interval(median)) median  ·  \(QueueDisplay.interval(p90)) P90")
                .monospacedDigit().foregroundStyle(.primary)
            Text("\(missed.count)/\(forecasts.count) above forecast · \(stress) stressed · \(rehearsals) device trials")
            if !pairs.isEmpty {
                Text("\(pairs.filter { $0.state == .completed }.count)/\(pairs.count) overlapping jobs succeeded")
            }
        }
        .foregroundStyle(.secondary)
        .help("Wait times use started jobs. Forecast errors compare measured RAM peaks with the original budget. Older jobs may have no telemetry.")
    }
}

struct BudgetMeter: View {
    let job: ResourceJob
    let budget: RAMBudget

    private var coverage: String {
        if job.peakSource == .reported { return "reported" }
        guard let data = job.observation else { return "legacy" }
        if data.stressed { return "stress" }
        if data.incomplete { return "partial" }
        return "\(data.samples) samples"
    }

    private var predictions: String {
        let forecast = job.forecast
        let actual = job.observation
        let elapsed = job.startedAt.flatMap { start in job.finishedAt.map { $0.timeIntervalSince(start) } }
        return "At launch → measured\nCPU \(QueueDisplay.percent(forecast?.cpu)) → \(QueueDisplay.percent(actual?.cpu))" +
            "\nGPU \(QueueDisplay.percent(forecast?.gpu)) → \(QueueDisplay.percent(actual?.gpu))" +
            "\nDuration \(QueueDisplay.interval(forecast?.duration)) → \(QueueDisplay.interval(elapsed))\n" +
            job.waitDetails
    }

    var body: some View {
        let bytes = job.peakBytes ?? 0
        let ratio = job.admittedGiB.map { Double(bytes) / (Double(max(1, $0)) * 1_073_741_824) }
        let tint = ratio.map { LoadLevel.usage($0).tint } ?? QueueDisplay.muted
        let label = [job.project, job.kind.rawValue, job.workload, job.task, job.isReservation ? "MCP" : nil]
            .compactMap { $0 }.joined(separator: " · ")
        let peak = bytes < (1 << 30)
            ? String(format: "%.0f MiB", Double(bytes) / 1_048_576)
            : String(format: "%.1f GiB", Double(bytes) / 1_073_741_824)
        let atStart = job.admittedGiB.map { "\($0) GiB" } ?? QueueDisplay.unavailable
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label).lineLimit(1).truncationMode(.middle).help(label)
                Spacer(minLength: 4)
                Text(budget.label).foregroundStyle(ActivityPalette.secondary)
            }
            HStack(spacing: 10) {
                Text("\(peak) / \(atStart)").monospacedDigit()
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.09)).overlay(alignment: .leading) {
                        Capsule().fill(tint.opacity(0.8)).frame(width: proxy.size.width * min(1, ratio ?? 0))
                    }
                }.frame(height: 5)
                Text(coverage).foregroundStyle(ActivityPalette.secondary)
            }.font(.caption)
        }
        .animateLoad(tint)
        .help(predictions)
        .accessibilityElement(children: .combine)
        .accessibilityHint(predictions)
    }
}
