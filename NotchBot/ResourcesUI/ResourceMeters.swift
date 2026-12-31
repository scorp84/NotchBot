import SwiftUI
import ResourceCore

private func percent(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "Unknown" }
    return String(format: "%.0f%%", value * 100)
}

/// Beside an active agent wave, keep just the queue signal. On quiet wings
/// there's room for the sampled CPU value as well.
struct ResourceWing: View {
    @ObservedObject var store: ResourceStore
    let compact: Bool

    var body: some View {
        if let snapshot = store.snapshot {
            let queue = snapshot.queue
            let count = queue.waiting.count
            let cpu = snapshot.metrics.cpuLoad
            let active = store.queueActive
            let summary = "CPU \(percent(cpu)), \(queue.running.count) running, \(count) queued"
                + (queue.paused ? ", queue paused" : "")
            if !compact || active {
                HStack(spacing: 7) {
                    if !compact {
                        HStack(spacing: 3) {
                            Image(systemName: "cpu")
                                .foregroundStyle(cpu > 0.8 ? AgentState.waiting.color : Harness.codex.tint)
                            Text(percent(cpu))
                        }
                    }
                    if active {
                        HStack(spacing: 3) {
                            Image(systemName: queue.paused ? "pause.fill" : count > 0 ? "list.number" : "play.fill")
                            let displayed = queue.paused || count > 0 ? count : queue.running.count
                            Text(displayed > 99 ? "99+" : "\(displayed)")
                        }
                        .foregroundStyle(queue.paused ? AgentState.waiting.color : AgentState.done.color)
                    }
                }
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summary)
                .help(summary)
            }
        } else if let error = store.readError {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(AgentState.waiting.color)
                .accessibilityLabel("Resource queue unavailable")
                .help(error)
        }
    }
}

struct ResourceMeters: View {
    let snapshot: QueueSnapshot

    var body: some View {
        let metrics = snapshot.metrics
        let swap = metrics.swapBytes.map { String(format: "%.1f GiB swap", Double($0) / 1_073_741_824) }
        let memory = metrics.reclaimableBytes.map { String(format: "%.1f GiB estimated free + file cache", Double($0) / 1_073_741_824) }
        let gpuReserved = snapshot.queue.running.contains { $0.kind.gpuIntensive }
        VStack(spacing: 12) {
            HStack(spacing: 20) {
                load("CPU", icon: "cpu", value: metrics.cpuLoad, tint: Harness.codex.tint, threshold: 0.8)
                    .help("System CPU utilization")
                load("GPU", icon: "square.3.layers.3d", value: metrics.gpuLoad, tint: Harness.cursor.tint, threshold: 0.85)
                    .help(gpuReserved ? "GPU reserved by a managed job" : "GPU utilization when reported by the driver")
            }
            HStack(spacing: 20) {
                state("Memory pressure", icon: "memorychip", value: metrics.memoryPressure)
                    .help([memory, swap].compactMap { $0 }.joined(separator: " · "))
                state("Thermal", icon: "thermometer.medium", value: metrics.thermal)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func load(_ name: String, icon: String, value: Double?, tint: Color, threshold: Double) -> some View {
        let color = (value ?? 0) > threshold ? AgentState.waiting.color : tint
        return VStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: icon).foregroundStyle(color)
                Text(name).foregroundStyle(.white.opacity(0.82))
                Spacer(minLength: 4)
                Text(percent(value))
                    .font(.system(size: value == nil ? 13 : 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }
            .font(.system(size: 12, weight: .semibold))
            .frame(height: 21)
            GeometryReader { geo in
                if let value, value.isFinite {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule()
                        .fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * CGFloat(min(1, max(0, value))))
                        .animation(.easeOut(duration: 0.24), value: value)
                } else {
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: 2))
                        path.addLine(to: CGPoint(x: geo.size.width, y: 2))
                    }
                    .stroke(.white.opacity(0.35), style: StrokeStyle(lineWidth: 2, dash: [4, 4]))
                }
            }
            .frame(height: 4)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(percent(value))
    }

    private func state(_ name: String, icon: String, value: String) -> some View {
        let color: Color
        switch value {
        case "normal", "nominal": color = AgentState.done.color
        case "warning", "fair", "serious": color = AgentState.waiting.color
        case "critical": color = AgentState.failed.color
        default: color = .white.opacity(0.8)
        }
        return HStack(spacing: 5) {
            Image(systemName: icon).foregroundStyle(color)
            Text(name).foregroundStyle(.white.opacity(0.78))
            Spacer(minLength: 2)
            Text(value.isEmpty ? "Unknown" : value.capitalized).foregroundStyle(color)
                .fontWeight(.semibold)
        }
        .font(.system(size: 11, weight: .medium))
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(value.isEmpty ? "Unknown" : value.capitalized)
    }
}
