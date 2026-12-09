import Foundation

/// AppView 的展示元数据。枚举 case 位于 Models/AppViewCases.swift，
/// 以便 Store 与无 UI 自检在不编译 Views 的情况下仍可解析视图路由。
extension AppView {
    var title: String {
        switch self {
        case .inbox: return "提醒总览"
        case .network: return "网络图"
        case .gantt: return "时间轴"
        case .list: return "列表"
        case .relation: return "关系图谱"
        case .persons: return "人员库"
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
        }
    }
}
