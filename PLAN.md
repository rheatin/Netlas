# Netlas UX 修复计划（v0.2.3 → worktree claude/netlas-ux-fixes-20261208）

范围：REVIEW.md 复审清单 5 处。原则：先计划后动手；主 checkout 不动、不合并；每处改完构建 + 同场景截图成对验证。

## 1. 日期选择器自绘（主菜）
- 现状：`InspectorView.swift` 的 `InspectorDateRow.dateEditorPopover` 用系统 `.graphical` DatePicker，英文月份/星期、popover 宽 290 而日历只占左侧、样式脱节。
- 改法：新增 `Sources/Netlas/Components/CalendarDatePicker.swift` 自绘月历：
  - 标题「2026年12月」+ ‹ › 翻月按钮；星期头 一二三四五六日（周一起始，Calendar.firstWeekday=2）；
  - 日格 32pt 热区；今日描环（accent 描边）；选中日 accent 实心填充白字；邻月日 tertiary 显示、点击跳转并选中；
  - 点选即回写（保留原时刻分量）并关闭 popover（回调 onPick）；
  - `includesTime` 时下方保留时间字段选择器，钉 `.environment(\.locale, zh_CN)`。
- 接入：`InspectorDateRow.dateEditorPopover` 换用新组件，popover 宽度改为贴合内容（264），保留头部「开始/截止日期 + 完成」与行内 ±1 天按钮、字段显示格式不变。
- 验证：关系图谱选中「一审举证期限」→ 点截止日期 → 截图（打开/翻月到 2027年1月/点选 22 日）→ 字段回写「12月22日 周二」、顶部横幅「剩余 2 天」变「剩余 15 天」；开始日期同样点开截图。

## 2. 关系图谱纵向居中
- 现状：`RelationGraphView.graphCanvas` 外层 frame 用 `.topLeading`，缩放后内容矮于视口时富余高度全堆下方（约 55% 空黑）。
- 改法：按轴计算 centering pad = max(0, (viewport − scaled)/2)，在外层 frame 后加 `.offset`；`contentPoint(for:)` 同步扣除 pad，保证捏合/按钮缩放锚点不漂。scrollToPoint 公式在有 pad 的轴上无滚动范围（fraction 钳 0），无需改。
- 验证：首开（onAppear 路径）与点 CanvasZoomBar 适应按钮（fitAndCenter 路径）各截一张，图谱应纵向居中。

## 3. 系统面板语言
- 现状：`AppResources/Info.plist` 只有 `CFBundleDevelopmentRegion = en`，无本地化声明；导出保存面板英文。
- 改法：
  - Info.plist：`CFBundleDevelopmentRegion` → `zh-Hans`；新增 `CFBundleLocalizations = [zh-Hans]`（app 唯一声明语言，系统外壳即跟随中文）；
  - 新增 `AppResources/zh-Hans.lproj/InfoPlist.strings`；`scripts/build-app.sh` 增加拷贝 `*.lproj` 到 Resources；
  - `NetlasApp.swift`：ContentView 钉 `.environment(\.locale, Locale(identifier: "zh_CN"))`，保证进程内系统控件（时间字段选择器等）中文呈现。
- 验证：菜单「项目与节点 → 导出 JSON 备份…」截保存面板。若仍英文，如实报告原因（系统语言协商），不假装修好。

## 4. 新建案件 sheet 孤立蓝点
- 现状：`ProjectEditorSheet.headerBar` 右侧只有一个 12pt 彩色圆点，无任何文字说明（默认蓝色时即截图里的孤立蓝点）。
- 改法：改为「圆点 + 颜色名」胶囊：`HStack { Circle(10) ; Text(color.label) }`，caption 字号、secondary 前景，让它读作「当前标识色」指示。
- 验证：新建案件 sheet 截图（默认蓝 + 点选紫色各一张更佳）。

## 5. 提醒模板小菜单
- 现状：`InspectorView.templateButton` 的 popover 是 190 宽纯文字按钮列表，无图标无说明。
- 改法：
  - `WorkspaceTemplate.swift` 给 `TemplateReminderPreset` 加 `summary`（如「共 4 条 · 提前 10/5/2/0 天」）与 `containsAlarm` 计算属性；
  - popover 重排：宽 252、padding 8；顶部标题「套用提醒模板」+ 一行 caption 说明；每行 = 图标（按 preset id 映射 SF Symbol，含闹钟级时橙色）+ 名称 + summary 小字，行底 `Color.primary.opacity(0.045)` 圆角 6，与 Inspector 的 pickerRow/字段面风格一致。行为不变（点按即套用并关闭）。
- 验证：Inspector 阶梯提醒卡点「套用模板」截图；点一项确认提醒被追加（再截图）。

## 收尾验证
- `scripts/build-app.sh` 0 error；
- Tests/StoreCheck 按 capture_v5.sh 的 swiftc 方式编译运行，PASS 数不低于基线；
- 截图存 `~/workspace/netlas/fixes-20261208/`，与改前图同名成对（before 用 qa-20261207 原图副本）；
- 报告写 `FIX-REPORT.md`；worktree 不合并，等 Char 看对比图决定。
