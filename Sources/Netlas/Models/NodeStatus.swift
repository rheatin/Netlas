import Foundation
import SwiftUI

/// 节点状态：标签、图标与语义色唯一出处。
/// 状态不只靠颜色：图标 + 文字标签让色盲用户也能分辨。
enum NodeStatus: String, Codable, CaseIterable, Identifiable, Sendable {
    case notStarted
    case inProgress
    case waiting
    case done
    case blocked
    case skipped

    var id: String { rawValue }

    /// 中文标签（唯一出处）
    var label: String {
        switch self {
        case .notStarted: return "未开始"
        case .inProgress: return "进行中"
        case .waiting: return "等待中"
        case .done: return "已完成"
        case .blocked: return "阻塞"
        case .skipped: return "未触发"
        }
    }

    /// 是否终态（已完成或未触发分支；终态不再计为逾期或触发待办提醒）
    var isTerminal: Bool {
        self == .done || self == .skipped
    }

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
