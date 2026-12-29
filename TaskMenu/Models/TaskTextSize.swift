import Foundation

/// The text size of the task lists and the task editor, as a scale of the
/// normal size. The steps are fixed so ⌘+ and ⌘− always land on the same
/// sizes, like a browser's zoom.
enum TaskTextSize {
    /// Titles are cut too soon past 150% in the 320 pt popover.
    static let steps: [Double] = [0.8, 0.9, 1.0, 1.15, 1.3, 1.5]
    static let normal = 1.0

    /// The step closest to `scale`, so a value from another build or a hand
    /// edit still lands on one of the sizes.
    static func snapped(_ scale: Double) -> Double {
        guard scale.isFinite else { return normal }
        return steps.min { abs($0 - scale) < abs($1 - scale) } ?? normal
    }

    /// The next step up, or nil at the largest size.
    static func bigger(than scale: Double) -> Double? {
        let current = snapped(scale)
        return steps.first { $0 > current }
    }

    /// The next step down, or nil at the smallest size.
    static func smaller(than scale: Double) -> Double? {
        let current = snapped(scale)
        return steps.last { $0 < current }
    }

    /// "115%", for the menu.
    static func percentLabel(_ scale: Double) -> String {
        "\(Int((snapped(scale) * 100).rounded()))%"
    }
}
