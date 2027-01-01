import SwiftUI

extension Worktree.Status {
    var tint: Color {
        switch self {
        case .ready: Pulse.mint
        case .review: Pulse.gold
        case .protected: ActivityPalette.cpu
        }
    }

    var symbol: String {
        switch self {
        case .ready: "checkmark.circle"
        case .review: "eye"
        case .protected: "lock"
        }
    }
}

struct CleanupStorage {
    struct Project: Identifiable {
        let id: String
        let name: String
        let rows: [Worktree]
        let bytes: Int64
        let color: Color
        var unknown: Int { rows.filter { $0.bytes == nil }.count }
        var measuredSize: String {
            if unknown == rows.count { return "—" }
            return (unknown == 0 ? "" : "≥ ") + CleanupStorage.size(bytes)
        }
    }

    let projects: [Project]
    let bytes: Int64
    let unknown: Int
    static let colors = [Neon.cyan, Neon.violet, Neon.mint, Pulse.gold, Pulse.coral, Color.cyan, Color.pink]

    init(_ rows: [Worktree]) {
        let groups = Dictionary(grouping: rows, by: { $0.repo.path })
        let names = Dictionary(grouping: groups.keys, by: { URL(fileURLWithPath: $0).lastPathComponent })
        projects = groups.keys.sorted().enumerated().map { index, path in
            let folder = URL(fileURLWithPath: path)
            let name = folder.lastPathComponent
            let items = groups[path] ?? []
            return Project(id: path, name: names[name]?.count == 1 ? name : folder.deletingLastPathComponent().lastPathComponent + "/" + name,
                           rows: items, bytes: items.compactMap(\.bytes).reduce(0,+), color: Self.colors[index % Self.colors.count])
        }.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
        bytes = rows.compactMap(\.bytes).reduce(0,+)
        unknown = rows.filter { $0.bytes == nil }.count
    }

    static func size(_ bytes: Int64) -> String {
        if bytes == 0 { return "0 B" }
        guard bytes >= 1_000_000_000 else { return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
        return (Double(bytes) / 1e9).formatted(.number.precision(.fractionLength(1))) + " GB"
    }
}

struct ProjectStorageChart: View {
    let storage: CleanupStorage
    @Binding var project: String?
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var focus: String? { hovered ?? project }
    private var selected: CleanupStorage.Project? { storage.projects.first { $0.id == focus } }
    private var accent: Color { selected?.color ?? storage.projects.first?.color ?? ActivityPalette.cpu }

    var body: some View {
        HStack(spacing: 24) {
            dial
            VStack(alignment: .leading, spacing: 9) {
                HStack(spacing: 7) {
                    Text("Storage by project").font(.system(size: 15, weight: .semibold)).tracking(-0.2)
                    Spacer()
                    if project != nil {
                        Button("All projects") { project = nil }.foregroundStyle(ActivityPalette.cpu)
                    }
                }
                if storage.projects.count > 4 {
                    ScrollView { ranking }.frame(height: 136)
                } else { ranking }
                Text("Linked worktrees only · Backups and shared blocks affect space freed" +
                     (storage.unknown > 0 ? " · \(storage.unknown) unmeasured" : ""))
                    .font(.caption).foregroundStyle(ActivityPalette.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 14).padding(.trailing, 22).padding(.vertical, 10)
        .neonPanel(accent)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: focus)
    }

    private var dial: some View {
        ZStack {
            // Fixed ticks stay outside the measured arcs, even for very small projects.
            Canvas { context, size in
                context.translateBy(x: size.width / 2, y: size.height / 2)
                for index in 0..<72 {
                    let major = index.isMultiple(of: 6)
                    let tick = Path(CGRect(x: -0.5, y: -82, width: 1, height: major ? 5 : 2))
                    context.fill(tick, with: .color(.white.opacity(major ? 0.48 : 0.18)))
                    context.rotate(by: .degrees(5))
                }
            }
            Circle().fill(RadialGradient(colors: [.black.opacity(0.42), .black.opacity(0.15), accent.opacity(0.10)],
                                         center: .center, startRadius: 20, endRadius: 60)).padding(25)
            Circle().strokeBorder(.white.opacity(0.09)).padding(30)
            Circle().stroke(.white.opacity(0.05), lineWidth: 13).padding(19)
            ForEach(Array(storage.projects.enumerated()), id: \.element.id) { index, entry in
                if entry.bytes > 0 {
                    let total = Double(max(storage.bytes, 1))
                    let start = Double(storage.projects.prefix(index).reduce(Int64(0)) { $0 + $1.bytes }) / total
                    let fraction = Double(entry.bytes) / total
                    NeonArc(color: entry.color, start: start, fraction: fraction, active: focus == entry.id)
                        .opacity(focus == nil || focus == entry.id ? 1 : 0.29)
                }
            }
            VStack(spacing: 3) {
                Text(selected?.measuredSize ?? (storage.unknown == 0 ? "" : "≥ ") + CleanupStorage.size(storage.bytes))
                    .font(.system(size: 23, weight: .semibold, design: .rounded)).monospacedDigit()
                    .tracking(-0.7).minimumScaleFactor(0.60)
                Text(selected?.name ?? "All projects").font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.72))
            }.lineLimit(1).frame(width: 101)
        }
        .frame(width: 168, height: 168).contentShape(Circle())
        .onContinuousHover { phase in
            switch phase {
            case .active(let point): hovered = hit(point)
            case .ended: hovered = nil
            }
        }
        .onTapGesture { point in
            let id = hit(point)
            project = project == id ? nil : id
        }
        .accessibilityElement(children: .combine)
    }

    private func hit(_ point: CGPoint) -> String? {
        let x = point.x - 84, y = point.y - 84
        guard hypot(x, y) >= 50, storage.bytes > 0 else { return nil }
        let angle = atan2(x, -y) / (2 * Double.pi)
        let value = (angle < 0 ? angle + 1 : angle) * Double(storage.bytes)
        var end: Int64 = 0
        for entry in storage.projects {
            end += entry.bytes
            if value < Double(end) { return entry.id }
        }
        return nil
    }

    private var ranking: some View {
        VStack(spacing: 2) {
            ForEach(storage.projects) { entry in
                let fraction = Double(entry.bytes) / Double(max(1, storage.bytes))
                Button { project = project == entry.id ? nil : entry.id } label: {
                    HStack(spacing: 9) {
                        Circle().fill(entry.color.neonHighlight).frame(width: 7, height: 7)
                            .shadow(color: entry.color, radius: solid ? 0 : 4)
                        Text(entry.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        Text("\(entry.rows.count)").font(.caption).foregroundStyle(.white.opacity(0.66))
                            .padding(.horizontal, 5).padding(.vertical, 2).background(.white.opacity(0.07), in: Capsule())
                        Spacer(minLength: 0)
                    }.frame(width: 154, alignment: .leading)
                    NeonBar(color: entry.color, fraction: fraction)
                    Text(entry.measuredSize).fontWeight(.semibold).frame(width: 87, alignment: .trailing)
                    Text(fraction.formatted(.percent.precision(.fractionLength(0))))
                        .foregroundStyle(entry.color.neonHighlight).frame(width: 39, alignment: .trailing)
                }
                .buttonStyle(StorageRowStyle(color: entry.color, highlighted: focus == entry.id))
                .opacity(focus == nil || focus == entry.id ? 1 : 0.64)
                .onHover { inside in
                    if inside { hovered = entry.id } else if hovered == entry.id { hovered = nil }
                }
                .help("\(entry.id) · \(entry.rows.count) linked worktrees · \(entry.unknown) unmeasured")
                .accessibilityLabel("\(entry.name), \(entry.rows.count) worktrees, \(entry.measuredSize)")
            }
        }
    }
}

private struct StorageRowStyle: ButtonStyle {
    let color: Color
    let highlighted: Bool
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) { configuration.label }
            .monospacedDigit().frame(height: 32).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 7).fill(color.opacity(highlighted ? 0.11 : 0)).padding(.horizontal, -7))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}
