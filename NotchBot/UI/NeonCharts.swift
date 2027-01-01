import SwiftUI

enum Neon {
    static let cyan = Color(red: 0.19, green: 0.76, blue: 1)
    static let violet = Color(red: 0.65, green: 0.40, blue: 1)
    static let mint = Color(red: 0.08, green: 0.97, blue: 0.76)
}

extension Color {
    var neonHighlight: Color {
        if self == Neon.violet { return Color(red: 0.98, green: 0.50, blue: 1) }
        if self == Neon.mint { return Color(red: 0.40, green: 1, blue: 0.87) }
        return Color(nsColor: NSColor(self).blended(withFraction: 0.35, of: .white) ?? NSColor(self))
    }
}

extension View {
    func neonPanel(_ accent: Color) -> some View { modifier(NeonPanel(accent: accent)) }
}

private struct NeonPanel: ViewModifier {
    let accent: Color
    @Environment(\.accessibilityReduceTransparency) private var solid

    func body(content: Content) -> some View {
        content
        .background {
            ZStack {
                Color(red: 0.067, green: 0.067, blue: 0.097)
                if !solid {
                    RadialGradient(colors: [accent.opacity(0.25), accent.opacity(0.055), .clear],
                                   center: UnitPoint(x: 0.13, y: 0.48), startRadius: 16, endRadius: 255)
                    LinearGradient(colors: [.white.opacity(0.045), .clear, Color.indigo.opacity(0.09)],
                                   startPoint: .top, endPoint: .bottomTrailing)
                }
            }.clipShape(RoundedRectangle(cornerRadius: 18))
        }
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(
            LinearGradient(colors: [accent.opacity(0.45), .white.opacity(0.09), .white.opacity(0.14)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)))
    }
}

struct NeonArc: View {
    let color: Color
    let start: Double
    let fraction: Double
    let active: Bool
    var compact = false
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        let inset = compact || fraction == 1 ? 0 : min(0.0035, fraction * 0.10)
        let arc = Circle().trim(from: start + inset, to: min(1, start + fraction - inset))
        let width: CGFloat = compact ? (active ? 9 : 7) : (active ? 16 : 13)
        let paint = AngularGradient(colors: [color.neonHighlight, color, color.opacity(solid ? 1 : 0.58),
                                             color, color.neonHighlight], center: .center,
                                    startAngle: .degrees(start * 360), endAngle: .degrees((start + fraction) * 360))
        ZStack {
            if !solid {
                arc.stroke(color.opacity(0.68), lineWidth: 6).padding(-width / 2).blur(radius: 6)
                arc.stroke(color.neonHighlight.opacity(0.54), lineWidth: 3).padding(width / 2).blur(radius: 4)
            }
            arc.stroke(paint, lineWidth: width).opacity(solid ? 1 : 0.56)
            arc.stroke(paint, lineWidth: 3.5).padding(-width / 2 + 1.75)
            arc.stroke(color.neonHighlight, lineWidth: 1.5).padding(-width / 2 + 0.75)
            arc.stroke(.white.opacity(0.55), lineWidth: 0.7).padding(-width / 2 + 0.35)
            arc.stroke(color.neonHighlight, lineWidth: 1.2).padding(width / 2 - 0.6)
        }.padding(compact ? 9 : 19).rotationEffect(.degrees(-90))
    }
}

struct NeonBar: View {
    let color: Color
    let fraction: Double
    @Environment(\.accessibilityReduceTransparency) private var solid

    var body: some View {
        GeometryReader { geo in
            let length = geo.size.width * fraction
            Capsule().fill(.white.opacity(0.08))
                .overlay(Capsule().strokeBorder(.white.opacity(0.045)))
                .overlay(alignment: .leading) {
                    if length > 0 {
                        Capsule().fill(LinearGradient(colors: [color.opacity(solid ? 1 : 0.46), color, color.neonHighlight],
                                                      startPoint: .leading, endPoint: .trailing))
                            .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.7))
                            .frame(width: length)
                            .shadow(color: solid ? .clear : color.opacity(0.72), radius: 5)
                            .overlay(alignment: .trailing) {
                                Capsule().fill(.white.opacity(0.84)).frame(width: min(length, 2), height: 5)
                                    .shadow(color: color.neonHighlight, radius: solid ? 0 : 3)
                            }
                    }
                }
        }.frame(height: 7)
    }
}

extension View {
    func smokedPanel() -> some View { modifier(SmokedPanel()) }
}

/// Keep the material independent of the reading, even as the level changes.
private struct SmokedPanel: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var solid
    private let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

    func body(content: Content) -> some View {
        content.background {
            if solid {
                shape.fill(Color(white: 0.145))
            } else {
                shape.fill(.ultraThinMaterial)
                    .overlay(shape.fill(Color(white: 0.065).opacity(0.60)))
                    .overlay(shape.fill(LinearGradient(
                        colors: [.white.opacity(0.085), .white.opacity(0.025), .black.opacity(0.065)],
                        startPoint: .topLeading, endPoint: .bottomTrailing)))
                    .shadow(color: .black.opacity(0.16), radius: 5, y: 3)
            }
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.045), .white.opacity(0.09)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}
