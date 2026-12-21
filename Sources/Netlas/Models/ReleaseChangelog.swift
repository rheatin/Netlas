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
            version: "0.7.0",
            date: "2026-12-21",
            headline: "操作留痕与多身份署名、案件卷宗概览、全站可搜索选择器与明暗对比度重构",
            highlights: [
                ReleaseHighlight(
                    id: "0.7.0-audit",
                    category: "操作审计",
                    title: "操作记录、当前操作人与安全定向还原",
                    detail: "独立追加写入 activity-log.jsonl（SHA-256 防篡改哈希链），侧栏左下角悬浮毛玻璃坞随时切换/命名本机操作人；支持按案/按人筛选、补充变更事由、三路字段合并选择性还原与涉密案卷合规脱敏。"
                ),
                ReleaseHighlight(
                    id: "0.7.0-dossier",
                    category: "案件卷宗",
                    title: "右侧案件卷宗概览与侧栏置顶排序",
                    detail: "聚焦单案按 ⌘⌥I 即可对照画布查阅重点风险、标的履行进度、各审级案号一键复制、我方/对方团队电话与本地卷宗目录；侧栏新增置顶、逾期临期排序及案件集重命名/成员管理/拖拽入组。"
                ),
                ReleaseHighlight(
                    id: "0.7.0-scale",
                    category: "效率跃升",
                    title: "全站可搜索选择器、人员无损合并与 ⌘K 升级",
                    detail: "全面升级当事人/律师/案件/节点关联下拉为可搜索键盘选择器；人员库支持重复主体无损合并、排序、键盘巡检与防抖自动保存；⌘K 改为回车就地聚焦定位、⌘↩ 跳关系图谱并置顶最近在办与硬死线。"
                ),
                ReleaseHighlight(
                    id: "0.7.0-canvas",
                    category: "画布与交互",
                    title: "甘特折叠汇总条、画布拖拽连线与图谱历史栈",
                    detail: "甘特/列表支持案件折叠（⌥ 一键全折叠）及折叠态法定死线汇总条；网络图支持端口拖拽直连；关系图新增 ⌘[/⌘] 后退前进历史栈；三大画布补齐 ⌘=/⌘-/⌘0/⇧⌘0/⌘J 快捷键与提醒总览键盘过堂。"
                ),
                ReleaseHighlight(
                    id: "0.7.0-contrast",
                    category: "视觉打磨",
                    title: "消除画布右侧死区、Liquid Glass Toast 与明暗 6 态校准",
                    detail: "修复 macOS 26 双轴滚动偏移死区并加入 240pt 超前预绘；Toast 升级紧凑 Liquid Glass 胶囊；重构明暗模式表面海拔层级与 6 种节点状态 WCAG AA 对比度，同步修复新建节点落地即逾期与法定死线自动四级提醒。"
                ),
            ]
        ),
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
