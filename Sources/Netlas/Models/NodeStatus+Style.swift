import SwiftUI

/// NodeStatus 的视觉表达：图标与颜色（唯一出处）。
/// 状态不只靠颜色：图标 + 文字标签让色盲用户也能分辨。
extension NodeStatus {
    var systemImage: String {
        switch self {
        case .notStarted: return "circle"
        case .inProgress: return "clock.fill"
        case .waiting: return "hourglass"
        case .done: return "checkmark.circle.fill"
        case .blocked: return "exclamationmark.octagon.fill"
        case .skipped: return "slash.circle"
        }
    }

    /// 语义色在浅色/深色模式下都有足够对比度。
    var color: Color {
        switch self {
        case .notStarted: return .secondary
        case .inProgress: return .blue
        case .waiting: return .orange
        case .done: return .green
        case .blocked: return .red
        case .skipped: return .secondary
        }
    }

    /// 状态点（小圆点）用的实色；未开始用灰色实心点，与文字标签配合。
    var dotColor: Color {
        switch self {
        case .notStarted: return .gray
        case .inProgress: return .blue
        case .waiting: return .orange
        case .done: return .green
        case .blocked: return .red
        case .skipped: return .secondary.opacity(0.6)
        }
    }
}
