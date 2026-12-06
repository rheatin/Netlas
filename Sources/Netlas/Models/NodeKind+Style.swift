import SwiftUI

/// NodeKind 的视觉表达：图标（唯一出处）。
extension NodeKind {
    var systemImage: String {
        switch self {
        case .milestone: return "diamond.fill"
        case .phase: return "rectangle.stack.fill"
        case .task: return "checkmark.square"
        case .branch: return "arrow.triangle.branch"
        }
    }
}
