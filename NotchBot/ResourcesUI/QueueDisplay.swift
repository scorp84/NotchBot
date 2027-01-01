import SwiftUI

enum QueueDisplay {
    static let ink = Color(red: 0.98, green: 0.976, blue: 0.984)
    static let sub = Color(red: 0.698, green: 0.686, blue: 0.722)
    static let muted = Color(red: 0.58, green: 0.573, blue: 0.62)
    static let ice = Color(red: 0.537, green: 0.737, blue: 1)
    static let mint = Pulse.mint
    static let plum = Color(red: 0.741, green: 0.651, blue: 1)
    static let gold = Pulse.gold
    static let rule = Color.white.opacity(0.10)
    static let unavailable = "—"

    static func percent(_ value: Double?, detailed: Bool = false) -> String {
        guard let value, value.isFinite else { return unavailable }
        return (value * 100).formatted(.number.precision(.fractionLength(detailed ? 1 : 0))) + "%"
    }

    static func memory(_ bytes: UInt64?) -> String {
        guard let bytes else { return unavailable }
        let gigabytes = Double(bytes) / 1_000_000_000
        if gigabytes >= 1 {
            return gigabytes.formatted(.number.precision(.fractionLength(1))) + " GB"
        }
        return (Double(bytes) / 1_000_000).formatted(.number.precision(.fractionLength(0))) + " MB"
    }

    static func elapsed(since start: Date?, now: Date) -> String {
        guard let start else { return unavailable }
        let duration = now.timeIntervalSince(start)
        guard duration.isFinite, duration < Double(Int.max) else { return unavailable }
        let seconds = Int(max(0, duration))
        if seconds >= 3600 {
            return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60)
        }
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

struct QueueRule: View {
    var body: some View {
        Rectangle()
            .fill(QueueDisplay.rule)
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

struct QueueActionStyle: ButtonStyle {
    let height: CGFloat
    var fontSize: CGFloat = 12
    var tint = QueueDisplay.ink

    func makeBody(configuration: Configuration) -> some View {
        QueueActionLabel(configuration: configuration, height: height, fontSize: fontSize, tint: tint)
    }

    private struct QueueActionLabel: View {
        let configuration: Configuration
        let height: CGFloat
        let fontSize: CGFloat
        let tint: Color

        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: fontSize, weight: .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
                .padding(.horizontal, height > 30 ? 12 : 10)
                .frame(height: height)
                .background(.white.opacity(configuration.isPressed ? 0.15 : hovering && enabled ? 0.09 : 0.045),
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.08))
                }
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .opacity(enabled ? 1 : 0.35)
                .onHover { hovering = $0 }
        }
    }
}
