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
            version: "0.8.0",
            date: "2026-12-24",
            headline: "原生悬浮 Liquid Glass AI 卷宗助理、macOS 26 Tahoe 双栏设置重构、全站弹窗毛玻璃统一与侧栏诉讼地位筛选",
            highlights: [
                ReleaseHighlight(
                    id: "0.8.0-ai-ingestion",
                    category: "AI 助理",
                    title: "全链路 AI 卷宗解析与自然语言入库",
                    detail: "支持 OpenAI / Anthropic / Gemini / Ollama 多协议端点、Keychain 密钥托管与发包前 PII 合规脱敏；本地直接解析 PDF、扫描件 Vision OCR 与 Excel/CSV 台账，提供 5 类智能分流、跨文档实体对齐、法定死线推算、双署名审计溯源与原子化批量入库。"
                ),
                ReleaseHighlight(
                    id: "0.8.0-ai-floating-panel",
                    category: "悬浮体验",
                    title: "Liquid Glass 悬浮 AI 面板与全窗口静默拖放",
                    detail: "将 AI 助手升级为原生悬浮毛玻璃面板（⌘⇧I / ⌥⌘V），采用 Spotlight 渐进式变形交互；在主窗口任意位置直接拖入文书文件，或从浏览器/微信/ERP 拖入选中文本即可自动唤起解析。"
                ),
                ReleaseHighlight(
                    id: "0.8.0-tahoe-settings",
                    category: "设置中心",
                    title: "macOS 26 Tahoe 双栏设置与 AI 角色库重构",
                    detail: "重构工作区设置与 AI 设置页面，采用左栏分组导航与分组卡片排布；支持粘贴端点地址自动探测协议与模型列表，并新增双列 AI 角色卡片墙与自定义指令编辑器。"
                ),
                ReleaseHighlight(
                    id: "0.8.0-liquid-glass-modals",
                    category: "视觉统一",
                    title: "全站弹窗 Liquid Glass 工艺统一与侧栏底坞精简",
                    detail: "全站 12 处业务弹窗与 ⌘K 快捷跳转统一升级为透底 Liquid Glass 表面、0.75pt 顶光高光边与一致边距；移除侧栏底坞重复 AI 按钮，让左下角操作人姓名完整显示。"
                ),
                ReleaseHighlight(
                    id: "0.8.0-sidebar-search",
                    category: "侧栏检索",
                    title: "侧栏搜索与筛选命令栏合一及诉讼地位筛选",
                    detail: "将侧栏搜索框与筛选操作收拢为统一命令栏，并新增按诉讼地位（原告、被告、被执行人等）快速过滤案件的能力。"
                ),
            ]
        ),
        ReleaseChangelogEntry(
            version: "0.7.2",
            date: "2026-12-22",
            headline: "网络图视口固定浮动案名与显隐开关、诉讼地位语义统一配色与完整下拉展示",
            highlights: [
                ReleaseHighlight(
                    id: "0.7.2-network-floating-lane",
                    category: "网络图",
                    title: "左侧浮动案件名视口固定与显隐开关",
                    detail: "将浮动案件名胶囊移出画布滚动层改为视口左缘固定渲染，彻底解决横向滚动时名称左侧被裁切的问题；同时在右下角缩放条旁新增 Liquid Glass「浮动案名」一键开关。"
                ),
                ReleaseHighlight(
                    id: "0.7.2-party-role-semantics",
                    category: "诉讼地位",
                    title: "按诉讼身份统一着色并完整展示「被执行人」",
                    detail: "侧栏、案件卷宗与人员库中的诉讼地位标签改为按原告/申请执行人/被告与被执行人/第三人统一语义着色，不再跟随案件色；同步提升案件编辑弹窗「诉讼地位」下拉高度，全部 10 项（含被执行人）无需滚动即可一次看全。"
                ),
                ReleaseHighlight(
                    id: "0.7.2-sidebar-dock-scrim",
                    category: "侧栏体验",
                    title: "侧栏底部悬浮毛玻璃坞防透字优化",
                    detail: "在侧栏左下角悬浮操作坞下方新增柔和渐隐遮罩与半透明抬升底衬，滚动长案件列表时操作栏依然清晰易读。"
                ),
            ]
        ),
        ReleaseChangelogEntry(
            version: "0.7.1",
            date: "2026-12-22",
            headline: "节点与案件就地操作记录 Tab、顶栏第 5 视图实时联动与卷宗快捷直达",
            highlights: [
                ReleaseHighlight(
                    id: "0.7.1-contextual-tabs",
                    category: "就地溯源",
                    title: "节点详情与案件卷宗顶部双 Tab 切换",
                    detail: "节点 Inspector（详情 | 操作记录）、案件卷宗抽屉（卷宗概览 | 操作记录）与案件编辑弹窗（基本信息 | 操作记录）统一升级顶部胶囊分段 Tab；支持按天分组对比字段新旧值、内联补充变更事由与原地三路还原，连续点选多节点/多案件时自动保持在操作记录 Tab。"
                ),
                ReleaseHighlight(
                    id: "0.7.1-workspace-tab",
                    category: "视图联动",
                    title: "顶部工具栏新增「操作记录」主视图 Tab",
                    detail: "将操作记录从侧栏移入顶部居中第 5 主视图 Tab（⌘7），释放侧栏纵向空间，并与侧栏单案聚焦、案件集及多维筛选 100% 实时联动（点中哪件案子即只看哪件案子的完整记录）。"
                ),
                ReleaseHighlight(
                    id: "0.7.1-dossier-entry",
                    category: "快捷入口",
                    title: "画布聚焦胶囊一键直达本案卷宗与记录",
                    detail: "单案聚焦态的顶部胶囊新增卷宗快捷按钮，无需离开网络图或时间轴即可一键滑出本案卷宗概览与操作记录。"
                ),
            ]
        ),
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
