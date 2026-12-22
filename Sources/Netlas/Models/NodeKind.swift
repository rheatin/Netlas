import Foundation

/// 节点类型：标签与图标唯一出处。
enum NodeKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case milestone
    case phase
    case task
    case branch

    var id: String { rawValue }

    /// 中文标签（唯一出处）
    var label: String {
        switch self {
        case .milestone: return "里程碑"
        case .phase: return "阶段"
        case .task: return "任务"
        case .branch: return "分支"
        }
    }

    var systemImage: String {
        switch self {
        case .milestone: return "diamond.fill"
        case .phase: return "rectangle.stack.fill"
        case .task: return "checkmark.square"
        case .branch: return "arrow.triangle.branch"
        }
    }
}
