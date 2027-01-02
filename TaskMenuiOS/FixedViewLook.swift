import SwiftUI

extension FixedView {
    /// Of its tile and its title.
    var color: Color {
        switch self {
        case .today: .blue
        case .scheduled: .red
        case .all: Color(.systemGray)
        case .completed: .green
        }
    }
}
