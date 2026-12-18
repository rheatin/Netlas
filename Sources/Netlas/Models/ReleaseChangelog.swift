import Foundation

struct ReleaseHighlight: Identifiable, Equatable {
    let id: String
    let category: String
    let title: String
    let detail: String
}

struct ReleaseChangelogEntry: Identifiable, Equatable {
    let version: String
    let date: String
    let headline: String
    let highlights: [ReleaseHighlight]
    var id: String { version }
}

enum ReleaseChangelog {
    static let entries: [ReleaseChangelogEntry] = [
        ReleaseChangelogEntry(
            version: "0.6.0",
            date: "2026-12-18",
            headline: "原生工艺重构、高密度侧栏、悬浮玻璃顶栏与确认建节点",
            highlights: [
                ReleaseHighlight(
                    id: "0.6.0-visual",
                    category: "视觉体系",
                    title: "统一设计令牌与暖调工艺",
                    detail: "新增 NetlasTheme 语义令牌体系，全仓半点字号与 UI 硬编码色值清零，大幅削减装饰边框，浅/深色通透一致。"
                ),
                ReleaseHighlight(
                    id: "0.6.0-sidebar",
                    category: "侧栏效率",
                    title: "高密度侧栏、首字微章与案件集叠卡",
                    detail: "移除系统侧栏多余缩进，改用 20pt 首字微章与紧凑双行布局提升 70+ 案可读性；案件集新增双层背卡露边与叠放微章。"
                ),
                ReleaseHighlight(
                    id: "0.6.0-canvas",
                    category: "画布空间",
                    title: "全出血画布与悬浮 Liquid Glass 顶栏",
                    detail: "移除顶部 52pt 不透明暗条，六大视图与右侧抽屉直通窗口顶端，原生玻璃工具栏悬浮其上。"
                ),
                ReleaseHighlight(
                    id: "0.6.0-newnode",
                    category: "交互防错",
                    title: "右侧边栏新建节点确认与直点控件",
                    detail: "新建节点改为在右侧 Inspector 边栏确认后落库（支持对照画布与取消零写入）；节点类型改 4 态一键直点，新增一键标记完成。"
                ),
                ReleaseHighlight(
                    id: "0.6.0-toast",
                    category: "操作反馈",
                    title: "统一右下角 Rex 风格撤销与更新 Toast",
                    detail: "状态切换、改期、建删与 ⌘Z/⇧⌘Z 均在右下角提供轻提示与一键撤销，版本更新提示与操作反馈收口到同一提示栈。"
                ),
                ReleaseHighlight(
                    id: "0.6.0-keyboard",
                    category: "键盘与画布",
                    title: "列表键盘巡检、关系图悬浮栏与甘特幽灵槽",
                    detail: "列表支持 ↑↓ / Space / ⌘↩ 键盘流；关系图顶栏收拢为单条玻璃胶囊且边标签悬停展开；甘特拖拽显示原位虚线槽与周末提示；提醒总览弱化零值 KPI。"
                ),
            ]
        ),
        ReleaseChangelogEntry(
            version: "0.5.0",
            date: "2026-12-10",
            headline: "当事人阵营联动、标准四表台账与侧栏案件集",
            highlights: [
                ReleaseHighlight(
                    id: "0.5.0-parties",
                    category: "阵营联动",
                    title: "当事人与经办律师绑定",
                    detail: "新增 PartySide 与经办律师代理绑定，跨阵营自动校验与翻转款项收付方向，冲突扫描覆盖关联方。"
                ),
                ReleaseHighlight(
                    id: "0.5.0-ledger",
                    category: "标准台账",
                    title: "标准四表 Excel 台账导出与历史迁移",
                    detail: "支持标准四表工作簿导入导出、多审级/当事人/经办人解析与异常体检，旧版 v0–v4 数据安全迁移。"
                ),
                ReleaseHighlight(
                    id: "0.5.0-groups",
                    category: "侧栏案件集",
                    title: "统一侧栏筛选、多选与案件集",
                    detail: "新增单位/阶段/关键词组合筛选、多选聚焦与可命名案件集，案件集随数据持久化并支持叠层导航。"
                ),
                ReleaseHighlight(
                    id: "0.5.0-guide",
                    category: "引导与日历",
                    title: "新手引导与系统日历同步",
                    detail: "新增四步新手引导与法定死线日历同步，提醒升级/闹钟强提醒与每日晨报统一管理。"
                ),
            ]
        ),
    ]

    static var latest: ReleaseChangelogEntry { entries[0] }

    static func entry(for version: String) -> ReleaseChangelogEntry? {
        var normalized = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if normalized.hasPrefix("v") || normalized.hasPrefix("V") {
            normalized.removeFirst()
        }
        return entries.first { $0.version == normalized }
    }
}
