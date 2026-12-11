import Foundation
import SwiftUI

/// 布局结果缓存：输入（数据 + 缩放 + 相关集）不变时复用上次结果。
/// 背景：布局 compute 是纯函数但不便宜；body 会在滚动、hover、选中、窗口变化时
/// 反复求值，若每次都重算布局，滚动帧率先死在这里（2026-12-06 性能修复）。
/// 用法：视图里 @State 持有一个 memo，body 里 resolve(key:) 取结果。
final class LayoutMemo<Result> {
    private var key: Int?
    private var value: Result?

    func resolve(key: Int, compute: () -> Result) -> Result {
        if self.key == key, let value {
            return value
        }
        let result = compute()
        self.key = key
        self.value = result
        return result
    }
}

/// 把影响布局与可视密度的全部输入打成一个哈希键。
/// 字段取全（标题/日期/时分/法定死线/清单/提醒/关系/备注/类型/状态/案件归档与案号），
/// 保证任何数据编辑都会使缓存失效；颜色不入键——它不影响几何，视图层按 store 实时取色。
func layoutKey(
    nodes: [Node],
    projects: [Project],
    links: [NodeLink] = [],
    scale: CGFloat,
    related: Set<UUID>?,
    headerWidth: CGFloat = 0
) -> Int {
    var hasher = Hasher()
    hasher.combine(nodes.count)
    for node in nodes {
        hasher.combine(node.id)
        hasher.combine(node.title)
        hasher.combine(node.projectID)
        hasher.combine(node.parentID)
        hasher.combine(node.kind.rawValue)
        hasher.combine(node.status.rawValue)
        hasher.combine(node.start)
        hasher.combine(node.end)
        hasher.combine(node.includesTime)
        hasher.combine(node.deadlineKind.rawValue)
        let progress = node.checklistProgress
        hasher.combine(node.checklist.count)
        hasher.combine(progress.done)
        hasher.combine(node.reminders.count)
        hasher.combine(node.reminders.filter { !$0.isDismissed }.count)
    }
    hasher.combine(links.count)
    for link in links {
        hasher.combine(link.id)
        hasher.combine(link.sourceNodeID)
        hasher.combine(link.targetNodeID)
        hasher.combine(link.kind.rawValue)
        hasher.combine(link.note)
    }
    hasher.combine(projects.count)
    for project in projects {
        hasher.combine(project.id)
        hasher.combine(project.name)
        hasher.combine(project.isArchived)
        hasher.combine(project.caseNumber)
    }
    hasher.combine(scale)
    hasher.combine(headerWidth)
    if let related {
        hasher.combine(related.count)
        for id in related.sorted(by: { $0.uuidString < $1.uuidString }) {
            hasher.combine(id)
        }
    } else {
        hasher.combine(-1)
    }
    return hasher.finalize()
}
