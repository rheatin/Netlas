import Foundation

/// 节点状态。标签集中定义于此；图标与颜色见 NodeStatus+Style.swift。
enum NodeStatus: String, Codable, CaseIterable, Identifiable {
    case notStarted
    case inProgress
    case waiting
    case done
    case blocked
    case skipped

    var id: String { rawValue }

    /// 中文标签（唯一出处；新增状态只改这里 + Style 扩展）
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
}
