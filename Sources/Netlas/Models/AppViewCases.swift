import Foundation

/// 顶层视图类型：模型层定义，供 Store 与无 UI 自检共同使用。
enum AppView: String, CaseIterable, Identifiable {
    case inbox
    case network
    case gantt
    case list
    case relation
    case persons

    var id: String { rawValue }

    /// 顶部视图切换器只展示工作台视图；提醒总览是侧栏的独立目的地。
    static var workspaceViews: [AppView] {
        [.network, .gantt, .list, .relation]
    }
}
