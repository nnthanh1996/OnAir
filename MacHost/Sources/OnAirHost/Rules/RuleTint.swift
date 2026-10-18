import OnAirFlow
import SwiftUI

extension Tint {
    var color: Color {
        switch self {
        case .trigger: Color(red: 0.12, green: 0.2, blue: 0.31)
        case .condition: Color(red: 0.93, green: 0.62, blue: 0.13)
        case .state: Color(red: 0.24, green: 0.5, blue: 0.92)
        case .action: Color(red: 0.2, green: 0.7, blue: 0.45)
        case .risky: Color(red: 0.86, green: 0.27, blue: 0.27)
        }
    }
}
