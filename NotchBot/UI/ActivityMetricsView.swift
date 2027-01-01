import SwiftUI
import ResourceCore

enum ActivityPalette {
    static let secondary = Color.white.opacity(0.65)
    static let muted = Color.white.opacity(0.52)
    static let divider = Color.white.opacity(0.10)
    static let cpu = Color(red: 0.56, green: 0.74, blue: 1)
    static let gpu = Color(red: 0.76, green: 0.66, blue: 1)
    static let memory = Color(red: 0.48, green: 0.84, blue: 0.72)
    static let queued = Color(red: 1, green: 0.79, blue: 0.48)
}

enum ActivityFormat {
    static func gibibytes(_ bytes: UInt64, digits: Int = 1) -> String {
        (Double(bytes) / 1_073_741_824).formatted(.number.precision(.fractionLength(digits)))
    }
}

struct ActivityMetricsView: View {
    let metrics: ResourceMetrics?
    let history: [ResourceMetrics]
    let compact: Bool

    private var chartGap: CGFloat { compact ? 22 : 14 }
    private var ramValue: String {
        guard let bytes = metrics?.usedMemoryBytes else { return "—" }
        let used = ActivityFormat.gibibytes(bytes)
        guard !compact, let total = metrics?.memoryBytes, total > 0 else { return "\(used) GiB" }
        return "\(used) / \(ActivityFormat.gibibytes(total, digits: 0)) GiB"
    }

    var body: some View {
        VStack(spacing: compact ? 8 : 9) {
            GeometryReader { proxy in
                let column = max(0, (proxy.size.width - chartGap * 2) / 3.25)
                HStack(spacing: chartGap) {
                    metric("CPU", icon: "cpu", value: QueueDisplay.percent(metrics?.cpuLoad),
                           tint: LoadLevel.usage(metrics?.cpuLoad).tint, samples: history.map { $0.cpuLoad })
                        .frame(width: column)
                        .help("System CPU utilization")
                    metric("GPU", icon: "square.3.layers.3d", value: QueueDisplay.percent(metrics?.gpuLoad),
                           tint: LoadLevel.usage(metrics?.gpuLoad).tint, samples: history.map(\.gpuLoad))
                        .frame(width: column)
                        .help("GPU utilization when reported by the driver")
                    metric("RAM", icon: compact ? nil : "memorychip", value: ramValue,
                           tint: LoadLevel.health(metrics?.memoryPressure).tint, samples: history.map { reading in
                               guard let used = reading.usedMemoryBytes, reading.memoryBytes > 0 else { return nil }
                               return Double(used) / Double(reading.memoryBytes)
                           }, pressures: history.map { LoadLevel.health($0.memoryPressure) })
                        .frame(width: column * 1.25)
                        .help("Height shows memory in use. Color follows macOS memory pressure.")
                }
            }
            .frame(height: compact ? 52 : 106)
            HStack(spacing: 0) {
                health("Thermal", icon: "thermometer.medium", value: metrics?.thermal)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !compact {
                    Text(metrics?.swapBytes.map { "Swap \(ActivityFormat.gibibytes($0)) GiB" } ?? "Swap —")
                        .foregroundStyle(ActivityPalette.secondary)
                        .frame(maxWidth: .infinity)
                }
                health("Memory pressure", icon: "memorychip", value: metrics?.memoryPressure)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.system(size: 12))
            .lineLimit(1)
        }
    }

    private func metric(_ title: String, icon: String?, value: String, tint: Color, samples: [Double?], pressures: [LoadLevel]? = nil) -> some View {
        let chart = VStack(spacing: compact ? 7 : 10) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(ActivityPalette.secondary)
                }
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(ActivityPalette.secondary)
                Spacer(minLength: 4)
                Text(value)
                    .foregroundStyle(.primary)
                    .font(.system(size: compact ? 15 : 17, weight: .semibold, design: .rounded).monospacedDigit())
            }
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            ActivitySparkline(dates: history.map(\.measuredAt), values: samples, tint: tint, showsDot: !compact, pressures: pressures)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value == "—" ? "Unavailable" : value)
        return Group {
            if compact { chart }
            else { chart.padding(.horizontal, 14).padding(.vertical, 12).smokedPanel() }
        }.animateLoad(tint)
    }

    private func health(_ title: String, icon: String, value: String?) -> some View {
        let color = LoadLevel.health(value).tint
        let label = value?.capitalized ?? "—"
        return HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(color)
            Text(title).foregroundStyle(ActivityPalette.secondary)
            Text(label).foregroundStyle(value == "normal" || value == "nominal" ? .primary : color).fontWeight(.medium)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value?.capitalized ?? "Unavailable")
        .animateLoad(color)
    }
}

private struct ActivitySparkline: View {
    let dates: [Date]
    let values: [Double?]
    let tint: Color
    let showsDot: Bool
    let pressures: [LoadLevel]?
    private var margin: CGFloat { showsDot ? 5 : 3 }
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        Canvas { context, size in
            let segments = points(in: size)
            let paint = shading(in: size)
            let highlight = tint.neonHighlight
            if showsDot {
                var grid = Path()
                for step in 0...2 {
                    let y = 5 + (size.height - 10) * CGFloat(step) / 2
                    grid.move(to: CGPoint(x: 0, y: y))
                    grid.addLine(to: CGPoint(x: size.width, y: y))
                }
                context.stroke(grid, with: .color(.white.opacity(0.13)), style: StrokeStyle(lineWidth: 0.7, dash: [2, 4]))
            }
            if segments.isEmpty {
                let line = Path { path in
                    path.move(to: CGPoint(x: 0, y: size.height - 1))
                    path.addLine(to: CGPoint(x: size.width, y: size.height - 1))
                }
                context.stroke(line, with: .color(ActivityPalette.divider),
                               style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            }
            for segment in segments {
                guard let first = segment.first, let last = segment.last else { continue }
                let line = Path { path in
                    path.move(to: first)
                    for point in segment.dropFirst() { path.addLine(to: point) }
                }
                var area = line
                area.addLine(to: CGPoint(x: last.x, y: size.height))
                area.addLine(to: CGPoint(x: first.x, y: size.height))
                area.closeSubpath()
                if !solid {
                    context.fill(area, with: .linearGradient(
                        Gradient(colors: [.white.opacity(0.055), .clear]),
                        startPoint: CGPoint(x: 0, y: line.boundingRect.minY), endPoint: CGPoint(x: 0, y: size.height)
                    ))
                    context.drawLayer { halo in
                        halo.addFilter(.blur(radius: showsDot ? 3.2 : 1.8))
                        halo.opacity = 0.32
                        halo.stroke(line, with: paint,
                                    style: StrokeStyle(lineWidth: showsDot ? 2.8 : 1.8, lineCap: .round, lineJoin: .round))
                    }
                }
                context.stroke(line, with: paint,
                               style: StrokeStyle(lineWidth: showsDot ? 1.6 : 1.35, lineCap: .round, lineJoin: .round))
            }
            if let segment = segments.last, let last = segment.last, values.last.flatMap({ $0 })?.isFinite == true,
               !segment.isEmpty {
                let radius: CGFloat = showsDot ? 3 : 1.7
                let mark = Path(ellipseIn: CGRect(x: last.x - radius, y: last.y - radius,
                                                 width: radius * 2, height: radius * 2))
                if !solid {
                    context.drawLayer { halo in
                        halo.addFilter(.blur(radius: showsDot ? 3 : 1.5))
                        halo.fill(Path(ellipseIn: mark.boundingRect.insetBy(dx: -1, dy: -1)), with: .color(tint))
                    }
                }
                context.fill(mark, with: .color(highlight))
                context.stroke(mark, with: .color(.white.opacity(0.8)), lineWidth: 0.75)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func shading(in size: CGSize) -> GraphicsContext.Shading {
        guard let pressures, let last = dates.last else {
            return .linearGradient(LoadLevel.historyRamp, startPoint: CGPoint(x: 0, y: size.height - margin),
                                   endPoint: CGPoint(x: 0, y: margin))
        }
        // RAM height and pressure are independent. Switch color on the time
        // axis only when macOS reports a change in pressure.
        let start = last.addingTimeInterval(-300)
        var stops: [Gradient.Stop] = []
        var previous: LoadLevel?
        for (date, level) in zip(dates, pressures) where date >= start && level != previous {
            let position = date.timeIntervalSince(start) / 300
            if let previous {
                stops.append(.init(color: previous.tint, location: max(stops.last?.location ?? 0, position - 0.006)))
            }
            stops.append(.init(color: level.tint, location: position))
            previous = level
        }
        guard stops.count > 1 else { return .color(previous?.tint ?? tint) }
        return .linearGradient(Gradient(stops: stops), startPoint: CGPoint(x: margin, y: 0),
                               endPoint: CGPoint(x: size.width - margin, y: 0))
    }

    private func points(in size: CGSize) -> [[CGPoint]] {
        guard let last = dates.last else { return [] }
        let span: TimeInterval = 5 * 60
        let start = last.addingTimeInterval(-span)
        var segments: [[CGPoint]] = []
        var segment: [CGPoint] = []
        for (date, sample) in zip(dates, values) where date >= start {
            guard let sample, sample.isFinite else {
                if !segment.isEmpty { segments.append(segment) }
                segment = []
                continue
            }
            let fraction = date.timeIntervalSince(start) / span
            let x = margin + (size.width - margin * 2) * fraction
            let y = margin + (size.height - margin * 2) * (1 - min(max(sample, 0), 1))
            segment.append(CGPoint(x: x, y: y))
        }
        if !segment.isEmpty { segments.append(segment) }
        return segments
    }
}
