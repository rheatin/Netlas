import SwiftUI
import AppKit

/// 确保单主窗口应用关闭最后窗口即退出，且冷启动遇到系统空窗口恢复态时自动拉起主窗口。
final class NetlasAppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (() -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            let hasMainWindow = NSApp.windows.contains { $0.canBecomeMain && $0.isVisible }
            if !hasMainWindow,
               let item = NSApp.windowsMenu?.items.first(where: { $0.title == "Netlas" }),
               let action = item.action {
                NSApp.sendAction(action, to: item.target, from: item)
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// Netlas 入口：多案件时间轴 / 网络图 / 期限风控（SwiftUI 原生 macOS app）。
@main
struct NetlasApp: App {
    @NSApplicationDelegateAdaptor(NetlasAppDelegate.self) private var appDelegate
    @State private var store = AppStore(
        useSeedOnly: ProcessInfo.processInfo.arguments.contains("-useSeed")
            || ProcessInfo.processInfo.arguments.contains("-perfLedger"),
        initialDataOverride: NetlasApp.initialDataOverride
    )
    @StateObject private var updater = UpdateService()

    /// 调试数据集：`-stressTest200` 压力测试数据；`-demoCaseGroup` 在种子数据中注入 1 个示例案件集（仅内存）。
    private static var initialDataOverride: AppData? {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-stressTest200") { return AppData.stressTest() }
        if args.contains("-demoCaseGroup") {
            var seed = AppData.seed()
            let ids = Array(seed.projects.prefix(3).map(\.id))
            seed.savedCaseGroups = [SavedCaseGroup(name: "重点诉讼专班", projectIDs: ids)]
            return seed
        }
        return nil
    }

    var body: some Scene {
        Window("Netlas", id: "main") {
            ContentView()
                .environment(store)
                .environmentObject(updater)
                .environment(\.locale, Locale(identifier: "zh_CN"))
        }
        .defaultSize(width: 1280, height: 800)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("撤销") { store.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(!store.canUndo)
                Button("重做") { store.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(!store.canRedo)
            }

            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    store.workspaceSettingsTab = 3
                    store.showWorkspaceSettings = true
                    updater.checkForUpdates()
                }
                Button("版本更新内容…") {
                    store.workspaceSettingsTab = 3
                    store.showWorkspaceSettings = true
                }
                Button("偏好设置与行业模板…") {
                    store.workspaceSettingsTab = 0
                    store.showWorkspaceSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandMenu("视图") {
                Button("提醒总览") { store.requestedView = .inbox }
                    .keyboardShortcut("1", modifiers: .command)
                Button("网络图") { store.requestedView = .network }
                    .keyboardShortcut("2", modifiers: .command)
                Button("时间轴") { store.requestedView = .gantt }
                    .keyboardShortcut("3", modifiers: .command)
                Button("列表") { store.requestedView = .list }
                    .keyboardShortcut("4", modifiers: .command)
                Button("关系图谱") { store.requestedView = .relation }
                    .keyboardShortcut("5", modifiers: .command)
                Button("人员库") { store.requestedView = .persons }
                    .keyboardShortcut("6", modifiers: .command)
                Button("操作记录") { store.openActivityLog(projectID: store.focusedProjectID) }
                    .keyboardShortcut("7", modifiers: .command)
                Divider()
                Button("切换侧边栏") {
                    let selector = #selector(NSSplitViewController.toggleSidebar(_:))
                    if NSApp.keyWindow?.firstResponder?.tryToPerform(selector, with: nil) != true {
                        NSApp.sendAction(selector, to: nil, from: nil)
                    }
                }
                .keyboardShortcut("s", modifiers: [.command, .control])
                Divider()
                Button("图谱后退") { store.navigateRelationBack() }
                    .keyboardShortcut("[", modifiers: [.command])
                    .disabled(!store.canNavigateRelationBack)
                Button("图谱前进") { store.navigateRelationForward() }
                    .keyboardShortcut("]", modifiers: [.command])
                    .disabled(!store.canNavigateRelationForward)
                Divider()
                Button("放大画布") { store.triggerCanvasCommand(.zoomIn) }
                    .keyboardShortcut("=", modifiers: [.command])
                Button("缩小画布") { store.triggerCanvasCommand(.zoomOut) }
                    .keyboardShortcut("-", modifiers: [.command])
                Button("实际大小 (100%)") { store.triggerCanvasCommand(.resetZoom) }
                    .keyboardShortcut("0", modifiers: [.command])
                Button("适应窗口") { store.triggerCanvasCommand(.fitToWindow) }
                    .keyboardShortcut("0", modifiers: [.command, .shift])
                Button("定位今天 / 居中焦点") { store.triggerCanvasCommand(.centerFocus) }
                    .keyboardShortcut("j", modifiers: [.command])
            }

            CommandMenu("项目与节点") {
                Button("新建节点") { _ = store.requestNewNode() }
                    .keyboardShortcut("n", modifiers: .command)
                    .disabled(store.data.projects.isEmpty)
                Button(store.vocabulary.newProjectTitle) { store.showNewProjectSheet = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Divider()
                Button("AI 智能识别工作台…") {
                    store.openAIWorkbench(lockingProjectID: store.focusedProjectID)
                }
                .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("粘贴截图或文本至 AI 识别") {
                    store.ingestPasteboardWithAI(lockingProjectID: store.focusedProjectID)
                }
                .keyboardShortcut("v", modifiers: [.command, .option])
                Divider()
                Button("显隐节点详情") { store.requestToggleInspector() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("删除选中节点") {
                    if let id = store.selectedNodeID { store.pendingDeleteNodeID = id }
                }
                .keyboardShortcut(.delete, modifiers: .command)
                .disabled(store.selectedNodeID == nil)
                Button("快速定位案件与关联…") {
                    store.showQuickJump = true
                }
                .keyboardShortcut("k", modifiers: .command)
                Button("设置/切换当前操作人…") {
                    store.showOperatorPopover = true
                }
                Divider()
                Button("导出标准台账 · 汇报精简版 (.xlsx)…") {
                    let targets = store.scopedProjects.isEmpty ? store.activeProjects : store.scopedProjects
                    _ = store.exportStandardLedgerToPanel(preset: .executiveSummary, projects: targets)
                }
                .disabled(store.scopedProjects.isEmpty && store.activeProjects.isEmpty)
                Button("导出标准台账 · 全库归档版 (4表 .xlsx)…") {
                    _ = store.exportStandardLedgerToPanel(preset: .fullArchive, projects: store.data.projects)
                }
                .disabled(store.data.projects.isEmpty)
                Button("从旧版手工台账迁移导入 (.xlsx)…") {
                    store.beginLedgerImportFromPanel()
                }
                Divider()
                Button("导出 JSON 备份…") {
                    _ = ExportService.exportBackupJSON(store.data)
                }
                Button("导入 JSON 备份…") {
                    do {
                        if let imported = try ExportService.importBackupJSON() {
                            store.importBackup(imported)
                        }
                    } catch {
                        store.reportError(error.localizedDescription)
                    }
                }
                Button("导出期限到日历 (.ics)…") {
                    _ = ExportService.exportDeadlinesICS(
                        nodes: store.data.nodes,
                        projects: store.data.projects
                    )
                }
                Divider()
                Button("载入示范数据…") {
                    store.pendingDemoReset = true
                }
                Button("清空为空白工作区…") {
                    store.pendingClearWorkspace = true
                }
                .disabled(store.data.projects.isEmpty)
            }
        }
    }
}
