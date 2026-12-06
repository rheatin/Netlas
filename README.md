# Netlas

多案件时间轴、网络图与期限风控工具（SwiftUI 原生 macOS 26 应用，零第三方依赖）。

面向律师及多项目并行推进场景设计：每个案件是一条独立泳道，支持法定死线与计划时间区分、节点内子动作清单、条件分支节点、阶梯提醒规则、跨案件语义关联与完成联动提醒。

## 四大视图

- **提醒总览**：每日风险与期限仪表盘，按跨案联动提醒、已逾期事项、已到期与近 7 日提醒、近 7 日截止节点、未来 8–30 日期限、等待外部反馈分区呈现，支持 KPI 卡片快捷筛选与一键处理。
- **网络图**：混合布局（先决依赖拓扑分层 + 时间主轴），按案件分泳道；区分先决依赖、共用证据、排期冲突、关联参考与父子/分支五类连线；选中节点时高亮相关链路并展示跨案交集说明胶囊。
- **时间轴**：按案件分组的甘特视图，固定左栏与顶部周刻度，支持法定死线护盾标记、逾期警示、子任务/分支缩进与汇总括号。
- **列表**：支持关键词搜索、风险筛选（全部 / 已逾期 / 法定死线 / 等待中 / 阻塞）与快捷右键状态切换。

## 构建与运行

```bash
swift build -c release
./scripts/build-app.sh   # 组装 Netlas.app（ad-hoc 签名）
open Netlas.app          # 双击亦可
```

调试与截屏验证参数（成对传参）：

```bash
open Netlas.app --args -useSeed YES -initialView inbox -windowSize 1360x840 -appearance light
open Netlas.app --args -useSeed YES -initialView network -selectNode "一审开庭" -appearance dark
```

运行自动化逻辑检查（45 项断言，覆盖 v0/v1 迁移、DAG 校验、幂等联动提醒、逾期与阶梯提醒计算）：

```bash
swiftc Sources/Netlas/Models/*.swift Sources/Netlas/Store/*.swift Tests/StoreCheck/main.swift -o /tmp/netlas-storecheck && /tmp/netlas-storecheck && rm -f /tmp/netlas-storecheck
```

## 架构分层

```
Sources/Netlas/
├── NetlasApp.swift            # @main 入口 + 单主窗口管理 + 菜单命令
├── Models/                    # 纯 Codable 值类型，不依赖视图状态
│   ├── AppData.swift          # 数据根（schemaVersion = 2 + v0/v1 迁移 + 律师示例数据）
│   ├── Project.swift          # 案件（名称、配色、案号、当事人、法院、归档态）
│   ├── Node.swift             # 节点（时间精度、期限刚性、范围摘要、清单、提醒、逾期计算）
│   ├── NodeDetails.swift      # DeadlineKind、ChecklistItem、ReminderRule、ReminderPreset
│   ├── NodeLink.swift         # LinkKind、NodeLink、TriggeredAlert（跨案关联单一事实源）
│   ├── NodeStatus.swift       # 六状态枚举（未开始/进行中/等待中/已完成/阻塞/未触发）
│   ├── NodeStatus+Style.swift # 状态图标与语义色
│   ├── NodeKind.swift         # 四类型枚举（里程碑/阶段/任务/分支）
│   ├── NodeKind+Style.swift   # 类型图标
│   └── DateFormats.swift      # 本地化日期与时分格式化
├── Store/
│   ├── DataStore.swift        # 持久化协议
│   ├── JSONFileStore.swift    # JSON 文件持久化
│   ├── ReminderScheduler.swift# macOS 本地系统通知同步（UNUserNotificationCenter）
│   └── AppStore.swift         # 单一事实源（@MainActor ObservableObject）
├── Layout/
│   ├── LayoutCache.swift      # 布局哈希缓存
│   ├── NetworkLayout.swift    # 网络图混合布局与多语义边路由
│   └── GanttLayout.swift      # 甘特分组布局与父子汇总括号
├── Views/
│   ├── AppView.swift          # 四视图注册枚举
│   ├── ContentView.swift      # NavigationSplitView + 工具栏风险角标 + 弹窗协调
│   ├── DeadlineInboxView.swift# 提醒总览仪表盘
│   ├── NetworkGraphView.swift # 网络图画布与跨案交集浮标
│   ├── GanttView.swift        # 甘特时间轴视图
│   ├── NodeListView.swift     # 搜索与筛选列表视图
│   ├── SidebarView.swift      # 案件搜索、在办与归档折叠侧栏
│   ├── InspectorView.swift    # 分组属性检查器（含模板提醒、清单、双向关联跳转）
│   ├── ProjectEditorSheet.swift # 案件新建与编辑弹窗
│   └── LinkEditorSheet.swift  # 关联与跨案交集编辑弹窗
└── Components/
    ├── NodeCardView.swift     # 网络图节点卡与里程碑卡
    ├── LegendView.swift       # Liquid Glass 漂浮图例
    ├── WarmCanvasBackground.swift
    └── GeometryKeys.swift
```

## 数据文件与迁移

- 位置：`~/Library/Application Support/Netlas/data.json`
- 格式：ISO 8601 Codable JSON，当前 `schemaVersion = 2`。
- 兼容迁移：读取 v0 或 v1 旧数据文件时，[AppData.swift](Sources/Netlas/Models/AppData.swift) 自动将旧 `dependencyIDs` 转为 `NodeLink(kind: .dependency)` 并升级到 v2，不丢失历史数据。
- 菜单栏「案件与节点 → 载入律师示例数据…」可随时重置为内置的 3 个示范诉讼/仲裁案件。
