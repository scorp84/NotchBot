import SwiftUI

/// Display only. The resource queue uses its own admission policy.
enum LoadLevel: Equatable {
    case easy, elevated, high, maximum, unknown

    static func usage(_ fraction: Double?) -> Self {
        guard let fraction, fraction.isFinite, fraction >= 0 else { return .unknown }
        switch fraction {
        case ..<0.5: return .easy
        case ..<0.7: return .elevated
        case ..<0.9: return .high
        default: return .maximum
        }
    }

    static func health(_ state: String?) -> Self {
        switch state {
        case "normal", "nominal": return .easy
        case "warning", "fair": return .elevated
        case "serious": return .high
        case "critical": return .maximum
        default: return .unknown
        }
    }

    var tint: Color {
        switch self {
        case .easy: Neon.mint
        case .elevated: Color(red: 1, green: 0.90, blue: 0.13)
        case .high: Color(red: 1, green: 0.49, blue: 0.055)
        case .maximum: Color(red: 1, green: 0.17, blue: 0.26)
        case .unknown: .gray
        }
    }

    // The vertical axis is the actual load. A sharp spike therefore crosses
    // every band without recoloring earlier samples or smoothing away peaks.
    static let historyRamp = Gradient(stops: [
        .init(color: easy.tint, location: 0),
        .init(color: easy.tint, location: 0.475),
        .init(color: elevated.tint, location: 0.515),
        .init(color: elevated.tint, location: 0.675),
        .init(color: high.tint, location: 0.715),
        .init(color: high.tint, location: 0.875),
        .init(color: maximum.tint, location: 0.915),
        .init(color: maximum.tint, location: 1)
    ])
}

extension View {
    func animateLoad(_ color: Color) -> some View {
        modifier(LoadTransition(color: color))
    }
}

private struct LoadTransition: ViewModifier {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .easeInOut(duration: 0.38), value: color)
    }
}
