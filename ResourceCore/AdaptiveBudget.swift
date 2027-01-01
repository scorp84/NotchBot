import Foundation

public enum PeakSource: String, Codable { case observed, reported }

public struct RAMBudget {
    public let gib: Int
    public let runs: Int
    public var label: String {
        runs >= 3 ? "\(gib) GiB learned · \(runs) runs" : "\(gib) GiB default · \(runs)/3 runs"
    }
}

public extension QueueState {
    /// The bounded queue history doubles as a local training window. No paths or arguments.
    func budget(for job: ResourceJob) -> RAMBudget {
        let baseline = job.kind.estimatedRAMGiB
        guard job.hasProfile else { return RAMBudget(gib: baseline, runs: 0) }
        let history = jobs.reversed().lazy.filter {
            $0.state == .completed && $0.project == job.project && $0.kind == job.kind &&
            $0.workload == job.workload && !$0.cancelRequested && ($0.peakBytes ?? 0) > 0 &&
            (!$0.isReservation || ($0.hasProfile && $0.peakSource != nil))
        }
        let recent = Array(history.prefix(10))
        func estimate(_ runs: [ResourceJob]) -> Int {
            guard runs.count >= 3, let peak = runs.compactMap(\.peakBytes).max() else { return baseline }
            return max(baseline / 2, Int(ceil(Double(peak) * 1.25 / 1_073_741_824)))
        }
        var gib = estimate(recent)
        // Reports can increase an estimate but never displace a higher measured
        // peak or justify lowering the default without three local measurements.
        if recent.contains(where: { $0.peakSource == .reported }) {
            gib = max(gib, estimate(Array(history.filter { $0.peakSource != .reported }.prefix(10))))
        }
        // External groups can miss detached workers. Preserve independently
        // learned CLI budgets even when reservations dominate recent history.
        if recent.contains(where: { $0.isReservation }) {
            let commands = Array(history.filter { !$0.isReservation }.prefix(10))
            if !job.isReservation || commands.count >= 3 { gib = max(gib, estimate(commands)) }
        }
        // CoreSimulator and Android guests can outlive the launcher and run
        // in separate groups. A small launcher peak cannot lower their floor.
        if job.kind == .simulator || job.kind == .emulator { gib = max(baseline, gib) }
        return RAMBudget(gib: gib, runs: recent.count)
    }
}
