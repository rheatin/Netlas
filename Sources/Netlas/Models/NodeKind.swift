import Foundation

/// 节点类型。标签集中定义于此；图标见 NodeKind+Style.swift。
enum NodeKind: String, Codable, CaseIterable, Identifiable {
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
}
