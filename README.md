# Netlas

多案件时间轴、网络图与期限风控工具（v0.4.6）。原生 SwiftUI macOS 26 应用，零第三方依赖。

面向律师及多项目并行推进场景：每个案件是一条独立泳道，区分法定死线与计划时间，支持子任务/条件分支、阶梯提醒、跨案语义关联、利害冲突扫描与本地卷宗文档引用。

## 概览

- 数据根为单一 JSON 文件，`schemaVersion = 3`；`@MainActor @Observable` 的 `AppStore` 是唯一事实源。
- 节点、案件、人员、连线、父子关系与冲突结果均为 O(1) 索引缓存，按 `dataRevision` 懒刷新；选中节点等纯 UI 操作不触发重建。
- 高频输入走 0.25s 防抖后台串行落盘；退出、撤销与导入前强制冲刷待写快照。
- 每日滚动备份写入 `Backups/`；迁移前与更新版本数据会额外快照，损坏文件隔离后回退只读种子数据。
- 平台 macOS 26.0+，Swift Package Manager 构建，无任何第三方依赖。

## 六大视图

- **提醒总览**：每日风险仪表盘，含跨案联动提醒、已逾期事项、到期/临近提醒、未来期限、等待反馈与利害冲突预警分区。
- **网络图**：先决依赖拓扑 + 时间主轴混合泳道，区分依赖、共用证据、排期冲突、关联参考与父子/分支连线；纵向滚进高泳道时案件名与节点数钉在顶部，横向滚动时每条泳道各带一枚浮动胶囊。首次打开按「离当前时间最近的节点簇优先、密度次之」定位；顶部高对比「更早 / 更晚」胶囊可直接跳到最早/最晚的隐藏节点，首个可见周标签带年份，鼠标在空白时间轴停留约半秒会显示「2025年3月14日 周五」完整日期；缩放条「居中焦点」可快速回到当前选中节点或最近簇。
- **时间轴**：按案件分组的甘特视图；支持条形直接拖拽改期、右缘拖拽调长、实时日期预览，以及法定死线改期确认。长跨度数据首次打开按「离当前时间最近优先、密度次之」锚定节点簇，顶部橙色/蓝色「更早 / 更晚」胶囊不再遮挡底部图例，点击会把最早/最晚的隐藏节点带回行头右侧；空白时间轴悬浮约半秒显示完整日期与年份，首个可见周标签也始终带年份，远处历史节点不会悄悄消失。
- **列表**：多选批处理（状态/顺延/删除，单帧撤销）、多维排序、当事人与文档搜索，以及当前筛选与排序下节点明细的 Excel 导出。
- **关系图谱**：节点 / 案件 / 人员三视角，无限语义缩放、归档穿透、同案同当事人跨案边与利益冲突高亮。
- **人员库**：集中人员档案、案件参与与关系网络、利害冲突扫描，并可一键定位到关系图谱。

## 核心能力

- **法定期限风控**：法定死线盾牌标识、逾期倒计时、阶梯提醒预设、三级闹钟引擎（普通通知 / 应用内常驻闹钟 / 未确认自动升格强提醒）。
- **利害冲突引擎**：直接冲突与 1 跳人员关系串联的关联方冲突，支持归档案件穿透与保存前草稿预检。
- **系统日历同步**：EventKit 直写「Netlas」日历，按节点稳定标识防重，权限与同步状态可在设置页查看。
- **案件台账 Excel 双向导入导出**：原生零依赖读写 `.xlsx`（支持 Deflate 压缩、双工作表 `诉讼登记`/`破产案件登记` 与 16 列标准台账），自动解析多行中文/紧凑日期重要节点、识别我方主体与第三人、按档案号/案号幂等合并并单步 `⌘Z` 撤销。智能案名优先提取「项目：」片段并做全批次零克隆消歧；导入可跳过已结案/Excel 隐藏行，并可原子清除内置示范案。入口统一位于侧栏底部「台账」、设置 → 数据备份与导出、菜单栏「项目与节点」与空白欢迎页；列表视图仅导出当前筛选节点明细。
- **统一侧栏筛选与多选聚焦**：关键词、`登记单位`、案件阶段与「仅待办」四维条件直接驱动右侧全部视图（提醒总览、网络图、时间轴、列表与关系图谱默认焦点）。在办案件平铺显示，单位筛选保留在顶部；点击「多选」后普通单击案件即可加入或移出多选聚焦，按住 `⌘` 单击同样点亮多选状态，从单案聚焦开始时会把首个案件一并纳入。松开 `⌘` 后普通单击任一案件只聚焦该案并清空其他多选；点击「全部」「人员库」「提醒总览」会退出多选批次。多选可命名保存为案件集，显示在「全部」下方；点击案件集按普通文件夹导航处理，不保留筛选、勾选或同步条状态，组内仍可继续搜索/筛选；在案件集内点开单案或多选仍保留组上下文，返回时回到该组总览而不是全部案件。案件集随数据持久化并支持右键删除。
- **新手引导与更新提示**：首次启动 10 步点按式引导，聚光灯吊住真实控件（工具栏 / 侧栏 / 底栏），依次讲导入台账、新建、筛选、⌘ 多选、案件集、⌘K、详情、提醒与设置；完成或跳过后记住版本不再自动弹出，可随时从设置「新手引导」重播。有新版本时底栏浮出更新提示。
- **卷宗文档**：macOS Bookmark 原地引用、Quick Look 预览、案件卷宗文件夹绑定；WPS/飞书/腾讯等分享文本可智能粘贴出干净链接与标题。
- **工作区与模板**：法律、通用、工程、咨询等行业模板及流程蓝图，可切换模板或回到空白工作区。
- **备份与更新**：每日自动备份、JSON 备份导入导出、ICS 导出；GitHub Releases / JSON 清单自动更新，不走 App Store。

- **点按式新手引导**：首次冷启动会逐步框选真实控件并旁侧说明视图切换、筛选、多选/案件集、台账导入导出、⌘K、提醒、备份与更新；设置 →「新手引导」可随时重播。

## 构建与运行

```bash
swift build -c release
./scripts/build-app.sh   # 组装 Netlas.app（ad-hoc 签名）
open Netlas.app
```

调试启动参数（成对传参）：

```bash
open Netlas.app --args -useSeed YES -initialView gantt -windowSize 1360x840 -appearance light
open Netlas.app --args -useSeed YES -initialView relation -selectNode "一审开庭" -appearance dark
```

- `-useSeed`：载入内置律师示例数据，内存态只读，不覆盖 `data.json`。
- `-stressTest200`：载入 200 节点压力测试数据集，同样不写盘。
- `-perfProbe`：启用 `PerfProbe` 帧率探针。
- `-initialView inbox|network|gantt|list|relation|persons`：指定首屏视图。
- `-windowSize 1360x840`、`-appearance light|dark`、`-selectNode <标题子串>`：截图与视觉验证辅助参数。

## 无 UI 自检

```bash
# 零警告编译
swift build -Xswiftc -warnings-as-errors

# 模型 / Store / 迁移 / 拖拽批处理 / 台账与性能自检（含 Section 37）
swiftc Sources/Netlas/Models/*.swift Sources/Netlas/Store/*.swift \
  Sources/Netlas/Layout/RelationGraphEngine.swift Tests/StoreCheck/main.swift \
  -o /tmp/netlas-storecheck && /tmp/netlas-storecheck && rm -f /tmp/netlas-storecheck

# 关系图布局与遍历性能基准
swiftc Sources/Netlas/Models/*.swift Sources/Netlas/Layout/RelationGraphEngine.swift \
  Sources/Netlas/Layout/RelationGraphLayouts.swift Tests/RelationGraphBench/main.swift \
  -o /tmp/netlas-relbench && /tmp/netlas-relbench && rm -f /tmp/netlas-relbench
```

## 目录结构

```
Sources/Netlas/
├── NetlasApp.swift                 # @main 入口、窗口与菜单命令
├── Components/                     # 复用控件
│   ├── CalendarDatePicker.swift
│   ├── CanvasZoomBar.swift
│   ├── GeometryKeys.swift
│   ├── InlineColorPicker.swift
│   ├── LegendView.swift
│   ├── NodeCardView.swift
│   └── WarmCanvasBackground.swift
├── Layout/                         # 纯布局引擎
│   ├── GanttLayout.swift
│   ├── LayoutCache.swift
│   ├── NetworkLayout.swift
│   ├── RelationGraphEngine.swift
│   └── RelationGraphLayouts.swift
├── Models/                         # Foundation-only 值类型
│   ├── AppData.swift
│   ├── AppViewCases.swift
│   ├── CalendarMonthGrid.swift
│   ├── CalendarSyncMapping.swift
│   ├── ColorPicking.swift
│   ├── DateFormats.swift
│   ├── DocumentAttachment.swift
│   ├── DocumentLink.swift
│   ├── InterestConflict.swift
│   ├── Node.swift
│   ├── NodeDetails.swift
│   ├── NodeKind.swift
│   ├── NodeKind+Style.swift
│   ├── NodeLink.swift
│   ├── NodeListExport.swift
│   ├── NodeStatus.swift
│   ├── NodeStatus+Style.swift
│   ├── Person.swift
│   ├── Project.swift
│   ├── SafeDecoding.swift
│   ├── ScheduleShift.swift
│   ├── TimeGrid.swift
│   └── WorkspaceTemplate.swift
├── Store/                          # 持久化、同步、备份与更新
│   ├── AppStore.swift
│   ├── CalendarSyncService.swift
│   ├── DataStore.swift
│   ├── DocumentStoreService.swift
│   ├── ExportService.swift
│   ├── JSONFileStore.swift
│   ├── PerfProbe.swift
│   ├── ReminderScheduler.swift
│   └── UpdateService.swift
└── Views/                          # 六个工作台视图与编辑器
    ├── AlarmOverlayBanner.swift
    ├── AppView.swift
    ├── ContentView.swift
    ├── DeadlineInboxView.swift
    ├── DocumentLinkEditorSheet.swift
    ├── DocumentManagerSheet.swift
    ├── EmptyWorkspaceWelcomeView.swift
    ├── GanttView.swift
    ├── InspectorSlideHost.swift
    ├── InspectorView.swift
    ├── LinkEditorSheet.swift
    ├── NetworkGraphView.swift
    ├── NodeListView.swift
    ├── PersonLibraryView.swift
    ├── ProjectEditorSheet.swift
    ├── QuickJumpOverlay.swift
    ├── RelationGraphView.swift
    ├── SidebarView.swift
    └── WorkspaceSettingsSheet.swift
```

## 数据文件

- 主数据：`~/Library/Application Support/Netlas/data.json`（ISO 8601 Codable JSON）。
- 备份：同目录 `Backups/`，含每日滚动快照、迁移前快照与更新版本数据快照。
- 兼容：v0/v1 旧字段自动迁移为 `NodeLink(kind: .dependency)`；未知枚举与新增字段按安全默认解码；更高 schema 版本以只读保护打开，绝不覆盖原文件。
