import AppKit
import ResourceCore
import SwiftUI

struct QueueProcessTree: View {
    let processes: [ProcessUsage]
    let primaryPID: Int32?

    static let pidWidth: CGFloat = 67
    static let metricWidth: CGFloat = 86

    private struct Entry: Identifiable {
        let process: ProcessUsage
        let depth: Int
        var id: Int32 { process.pid }
    }

    private var entries: [Entry] {
        let ordered = processes.sorted { $0.pid < $1.pid }
        let pids = Set(ordered.map(\.pid))
        let children = Dictionary(grouping: ordered, by: \.parentPID)
        let roots = ordered.filter { !pids.contains($0.parentPID) }
        var result: [Entry] = []
        var visited = Set<Int32>()

        // A parent can exit between samples. Show its descendants as separate roots.
        for root in roots + ordered {
            guard !visited.contains(root.pid) else { continue }
            var stack = [Entry(process: root, depth: 0)]
            while let next = stack.popLast() {
                guard visited.insert(next.id).inserted else { continue }
                result.append(next)
                for child in (children[next.id] ?? []).reversed() {
                    stack.append(Entry(process: child, depth: next.depth + 1))
                }
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Process tree")
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("PID").frame(width: Self.pidWidth, alignment: .trailing)
                column("CPU")
                column("RAM")
                column("GPU")
            }
            .font(.system(size: 12))
            .foregroundStyle(QueueDisplay.sub)
            .frame(height: 25)
            if processes.isEmpty {
                Text("Process activity unavailable")
                    .font(.system(size: 12))
                    .foregroundStyle(QueueDisplay.sub)
                    .frame(minHeight: 33)
            } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in row(entry) }
                }
            }
        }
    }

    private func row(_ entry: Entry) -> some View {
        let process = entry.process
        let isPrimary = process.pid == primaryPID
        let tint = isPrimary ? QueueDisplay.ink : QueueDisplay.sub
        let cpu = QueueDisplay.percent(process.cpu, detailed: true)
        let memory = QueueDisplay.memory(process.memoryBytes)
        let gpu = process.gpu?.rawValue ?? QueueDisplay.unavailable
        let name = QueueProcessIcon.displayName(process.name)
        return HStack(spacing: 12) {
            HStack(spacing: 8) {
                if entry.depth > 0 {
                    QueueProcessBranch()
                        .stroke(QueueDisplay.muted.opacity(0.55), style: StrokeStyle(lineWidth: 1, lineCap: .round))
                        .frame(width: 14, height: 33)
                        .padding(.leading, CGFloat(min(entry.depth, 8) - 1) * 21)
                        .accessibilityHidden(true)
                }
                QueueProcessIcon(process: process, fallbackSymbol: "terminal", size: 16)
                Text(name)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(name)
            Text(String(process.pid))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(QueueDisplay.muted)
                .frame(width: Self.pidWidth, alignment: .trailing)
            column(cpu)
            column(memory)
            column(gpu)
                .foregroundStyle(process.gpu == nil ? QueueDisplay.sub : QueueDisplay.plum)
        }
        .font(.system(size: 13, weight: isPrimary ? .semibold : .regular).monospacedDigit())
        .foregroundStyle(tint)
        .frame(height: 33)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name), PID \(process.pid), CPU \(cpu), RAM \(memory), GPU \(gpu)")
    }

    private func column(_ value: String) -> some View {
        Text(value)
            .lineLimit(1)
            .frame(width: Self.metricWidth, alignment: .trailing)
    }
}

private struct QueueProcessBranch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 0))
        path.addLine(to: CGPoint(x: 1, y: rect.midY - 5))
        path.addQuadCurve(to: CGPoint(x: 6, y: rect.midY), control: CGPoint(x: 1, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

struct QueueProcessIcon: View {
    let process: ProcessUsage?
    var bundleID: String? = nil
    let fallbackSymbol: String
    let size: CGFloat

    var body: some View {
        ApplicationIcon(process: process, bundleID: bundleID, size: size) {
            Image(systemName: fallbackSymbol)
                .font(.system(size: size * (size <= 16 ? 0.88 : 0.69), weight: .medium))
                .foregroundStyle(QueueDisplay.sub)
        }
    }

    static func displayName(_ name: String) -> String {
        name.lowercased() == "ffmpeg" ? "FFmpeg" : name
    }
}
