# Netlas 残留缺陷修复 PLAN（worktree，2026-12-07 凌晨）

## 背景（评审结论）
- 评审对象：HEAD `5f622b5`（v0.2.0，Gemini neon 守门 + Codex 实现，2026-12-06 晚）。
- 构建与测试已验证：`swift build` 0 error / 0 warning；`Tests/StoreCheck` ALL PASS；
  `Tests/RelationGraphBench` ALL PASS（Flow 布局 0 overlaps / 0 edge->card）。
- 六条投诉中五条已解决或明显好转；唯一明确残留：**画布首次打开不自动适应窗口，
  内容在视口边缘被切**（截图证据见 `~/workspace/netlas/screenshots-v5/`）。
- 本 PLAN 只修这一类缺陷，不动其他行为，不动 data.json，不动主 checkout。

## 任务清单（每项：改动 + 验证方式）

### 1. NetworkGraphView：首次打开无选中节点时自动适应窗口
- 改动：`Sources/Netlas/Views/NetworkGraphView.swift`
  - 现有 `onAppear`（0.3s 延后）只做 `scrollToNode`；改为：有选中节点时保持原样滚动定位，
    无选中节点且首次出现时调用现有 `fitToWindow(viewport:layoutWidth:)`（加
    `@State didInitialFit` 只执行一次，避免切换视图时重置用户缩放）。
  - 不改 `fitToWindow` 本身（已有，手动 ⤢ 按钮共用）。
- 验证：worktree 构建 0 error；重截 07（无选中 1470）—— 全部 3 条泳道与 12 月 28 日节点
  完整入框、左右无切卡；01（选中节点 1470）行为不变（仍居中选中节点）。

### 2. GanttView：首次打开自动适应窗口
- 改动：`Sources/Netlas/Views/GanttView.swift`
  - 在 `.navigationTitle("时间轴")` 后加 `.onAppear`（0.3s 延后，与网络图一致），首次出现时
    调用现有 `fitToWindow(viewport:layout:)`（加 `@State didInitialFit` 只执行一次）。
  - 不改 `fitToWindow` 本身（已有，手动 ⤢ 按钮共用）。
- 验证：worktree 构建 0 error；重截 05（甘特 1470）—— 1 月以后的条不再被右缘切掉；
  行头（粘性列）与依赖箭头保持不变。

### 3. RelationGraphView：可读缩放下限 0.80 → 0.55（恢复 v3 规格书公式）
- 改动：`Sources/Netlas/Views/RelationGraphView.swift`，`focusAtReadableZoom` 内
  `min(1.0, max(0.80, naturalFit))` 改为 `min(1.0, max(0.55, naturalFit))`。
  依据：`codex_v3_polish.md` P0 #2 要求 `fitZoom = min(1.0, max(0.55, ...))`，
  使全部列干净入框；实现偏离了自己的规格。
  说明：种子数据在 1470 宽下 naturalFit 约 0.76，仍 ≥ 0.70 的 detail LOD 阈值，
  边注 pills 与列头保持显示；只有更大图谱才会落入 compact LOD（届时用户可捏合放大）。
- 验证：worktree 构建 0 error；重截 08（关系图谱深色 1470）—— 最右列（远期影响）
  完整入框，边注 pills 与列头仍可见；缩放显示约 76%。

## 不做
- 不恢复/不修改 `data.json`（当前 live 文件为空 v2，真实数据在
  `data.json.bak-v1-purah`，恢复与否等 Char 定）。
- 不改布局算法、不限流边、柱间距与 LOD 阈值；不改提醒/文档/更新器等其他功能。
- 不提交、不合并、不动主 checkout；worktree 原样留待 Char 审。

## 完成标准
- `scripts/build-app.sh` 0 error / 0 warning（worktree 内）。
- `Tests/StoreCheck` ALL PASS；`Tests/RelationGraphBench` ALL PASS（回归未动逻辑，须仍通过）。
- 上述三张重截图与 v5 原图前后对比，缺陷消失且无新裁切/遮挡。

## 修正记录（验证中发现，2026-12-07 01:55）
- 第 3 项初验：下限改 0.55 后 1470 宽下缩放到 55%，全部列入框，但 LOD 落入 compact
  （<0.70），列头与边注 pills 被 `lod == .detail` 门控隐藏——默认视图丢了关键信息，
  不满足本 PLAN 第 3 项的验证标准（"边注 pills 与列头仍可见"）。
- 追加改动（同文件 `RelationGraphView.swift`）：两处 `lod == .detail` 门控改为
  `lod != .overview`，列头/边注只在 overview（<0.42）隐藏，compact 也显示。
  未动 LOD 阈值本身，未动卡片密度分级。
- 重新验证：构建 0 error；重截 08——最右列入框，且边注 pills 与列头在 55% 下可见。
