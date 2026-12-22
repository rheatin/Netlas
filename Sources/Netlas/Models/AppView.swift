import Foundation

/// 顶层视图类型及展示元数据：供视图层、Store 与无 UI 自检共同使用。
enum AppView: String, CaseIterable, Identifiable {
    case inbox
    case network
    case gantt
    case list
    case relation
    case persons
    case activity

    var id: String { rawValue }

    /// 顶部视图切换器展示工作台视图；提醒总览与人员库是侧栏的独立目的地。
    static var workspaceViews: [AppView] {
        [.network, .gantt, .list, .relation, .activity]
    }

    var title: String {
        switch self {
        case .inbox: return "提醒总览"
        case .network: return "网络图"
        case .gantt: return "时间轴"
        case .list: return "列表"
        case .relation: return "关系图谱"
        case .persons: return "人员库"
        case .activity: return "操作记录"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: return "bell.badge"
        case .network: return "point.3.connected.trianglepath.dotted"
        case .gantt: return "chart.bar"
        case .list: return "list.bullet"
        case .relation: return "network"
        case .persons: return "person.2.fill"
        case .activity: return "clock.arrow.circlepath"
        }
    }
}
