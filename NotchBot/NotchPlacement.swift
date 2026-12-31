import Foundation
import CoreGraphics

/// Horizontal placement of the notch bar on its screen.
struct NotchPlacement: Equatable {
    /// Bar center minus the screen's horizontal center, in points. Positive is right. Zero sits on the physical notch.
    var centerOffset: CGFloat

    static let snapRadius: CGFloat = 20
    static let dragThreshold: CGFloat = 4
    static let edgeMargin: CGFloat = 8
    static let defaultsKey = "notch.centerOffset"

    static let centered = NotchPlacement(centerOffset: 0)

    /// Keep the visible shape fully on screen. If the shape is wider than the screen, return centered.
    func clamped(screenFrame: CGRect, shapeWidth: CGFloat) -> NotchPlacement {
        guard shapeWidth < screenFrame.width else { return .centered }
        let limit = max(0, (screenFrame.width - shapeWidth) / 2 - Self.edgeMargin)
        return NotchPlacement(centerOffset: min(max(centerOffset, -limit), limit))
    }

    /// On release, a center within snapRadius becomes centered. During a drag, do not snap.
    func snapped() -> NotchPlacement {
        guard abs(centerOffset) <= Self.snapRadius else { return self }
        return .centered
    }

    static func load(from defaults: UserDefaults) -> NotchPlacement {
        guard let number = defaults.object(forKey: defaultsKey) as? NSNumber else {
            return .centered
        }
        let offset = number.doubleValue
        guard offset.isFinite else { return .centered }
        return NotchPlacement(centerOffset: offset)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(Double(centerOffset), forKey: Self.defaultsKey)
    }
}
