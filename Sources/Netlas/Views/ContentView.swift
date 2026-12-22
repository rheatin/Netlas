import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 主界面：NavigationSplitView（侧栏 + 内容区 + Inspector）。
/// 视图切换用顶部工具栏 segmented control；上次视图与窗口大小用 @AppStorage 记住。
struct ContentView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject var updater: UpdateService

    @State private var currentView: AppView
    @State private var lastWorkspaceView: AppView
    @State private var showSeedAlert = false
    @State private var lastInspectorNodeID: UUID?
    @State private var safetyBannerDismissed = false
    @State private var dismissedUpdateVersion: String?
    @State private var showUpdateToast = false
    @State private var onboardingAnchors: [String: CGRect] = [:]
    @State private var aiFloatingPanel = AIFloatingPanelController()
    @State private var isGlobalAIDropTargeted = false
    @State private var hostWindow: NSWindow?
    /// 窗口尺寸保存的防抖任务（拖动改尺寸时只在停稳后写一次，见 saveWindowSize）。
    @State private var windowSizeSaveTask: Task<Void, Never>?
    @AppStorage(OnboardingTourStorage.versionKey) private var onboardingVersion = 0
    @AppStorage("netlas.windowWidth") private var storedWidth: Double = 1280
    @AppStorage("netlas.windowHeight") private var storedHeight: Double = 800

    /// 调试启动参数 -windowSize 1100x700：指定窗口尺寸（截图矩阵用），并禁止把测试尺寸存成记忆尺寸。
    private let argWindowSize: NSSize?
    /// 调试启动参数 -selectNode <标题子串>：启动即选中该节点（Inspector 打开状态截图用）。
    private let argSelectNode: String?
    /// 调试启动参数 -appearance light|dark：强制外观（截图矩阵用，不改系统设置）。
    private let argAppearance: String?
    /// 调试启动参数 -demoUpdateToast YES（仅 -useSeed 时生效）：注入一条示例更新提示。
    private let demoUpdateInfo: ReleaseInfo?

    private static func argValue(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    init() {
        // 启动参数 -initialView inbox|network|gantt|list|relation 优先（截图验证用），否则恢复上次视图（首次默认提醒总览）。
        let args = ProcessInfo.processInfo.arguments
        let resolvedInitialView: AppView
        if let index = args.firstIndex(of: "-initialView"),
           index + 1 < args.count,
           let view = AppView(rawValue: args[index + 1]) {
            resolvedInitialView = view
        } else {
            let raw = UserDefaults.standard.string(forKey: "netlas.lastView") ?? AppView.inbox.rawValue
            resolvedInitialView = AppView(rawValue: raw) ?? .inbox
        }
        _currentView = State(initialValue: resolvedInitialView)
        _lastWorkspaceView = State(
            initialValue: AppView.workspaceViews.contains(resolvedInitialView) ? resolvedInitialView : .network
        )
        if let raw = Self.argValue("-windowSize") {
            let parts = raw.split(separator: "x")
            if parts.count == 2, let w = Double(parts[0]), let h = Double(parts[1]) {
                argWindowSize = NSSize(width: w, height: h)
            } else {
                argWindowSize = nil
            }
        } else {
            argWindowSize = nil
        }
        argSelectNode = Self.argValue("-selectNode")
        argAppearance = Self.argValue("-appearance")
        if args.contains("-useSeed"), Self.argValue("-demoUpdateToast") == "YES" {
            demoUpdateInfo = ReleaseInfo(
                version: "0.6.0",
                notes: "",
                downloadURL: nil,
                sha256: nil,
                releasePageURL: nil
            )
        } else {
            demoUpdateInfo = nil
        }
    }

    var body: some View {
        @Bindable var bindableStore = store
        // 三栏最小宽度之和必须 ≤ 窗口最小宽度 1100，否则小窗口下必有栏被压裁：
        // 侧栏 230 + 正文 560 + Inspector 280 = 1070 ≤ 1100 ✓
        NavigationSplitView {
            SidebarView(store: store, currentView: $currentView)
                .navigationSplitViewColumnWidth(min: 230, ideal: 264, max: 310)
        } detail: {
            ZStack(alignment: .top) {
                ZStack(alignment: .trailing) {
                    detailView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // 始终保持挂载在屏幕右侧外，开启/关闭仅走 Core Animation 层平移。
                    InspectorSlideBridge(store: store, lastInspectorNodeID: $lastInspectorNodeID)
                        .zIndex(6)
                }
                .clipped()
                .ignoresSafeArea(.container, edges: .top)
                .background(WindowConfigurator(onResolveWindow: { window in
                    if hostWindow !== window {
                        hostWindow = window
                    }
                }))

                // 闹钟 / 安全提示浮层：紧贴浮动工具栏下方，不再挤压顶栏或形成不透明色块。
                DetailTopBanners(
                    store: store,
                    safetyBannerDismissed: $safetyBannerDismissed
                )
                .padding(.top, NetlasTheme.Layout.floatingToolbarHeight)
                .zIndex(5)

                if isGlobalAIDropTargeted {
                    ambientAIDropOverlay
                        .transition(.opacity)
                        .zIndex(45)
                }
            }
            .onDrop(of: AppStore.aiAcceptedDropTypes, isTargeted: $isGlobalAIDropTargeted) { providers in
                store.handleAIDrop(providers: providers, lockingProjectID: store.focusedProjectID)
            }
            .animation(NetlasTheme.Motion.hover, value: isGlobalAIDropTargeted)
            .overlay(alignment: .bottomTrailing) {
                let updateInfo = activeUpdateInfo
                Group {
                    if updateInfo != nil || store.transientFeedback != nil {
                        GlassEffectContainer(spacing: 0) {
                            VStack(alignment: .trailing, spacing: NetlasTheme.Space.s8) {
                                if let updateInfo {
                                    UpdateToast(
                                        info: updateInfo,
                                        onUpdate: {
                                            store.workspaceSettingsTab = 3
                                            store.showWorkspaceSettings = true
                                            showUpdateToast = false
                                        },
                                        onLater: {
                                            dismissedUpdateVersion = updateInfo.version
                                            showUpdateToast = false
                                        }
                                    )
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                                if let feedback = store.transientFeedback {
                                    ActionToastView(
                                        feedback: feedback,
                                        onUndo: { store.undo() },
                                        onAction: {
                                            if feedback.action == .openChangelog {
                                                store.workspaceSettingsTab = 3
                                                store.showWorkspaceSettings = true
                                                store.dismissFeedback()
                                            }
                                        },
                                        onDismiss: { store.dismissFeedback() }
                                    )
                                    .onHover { store.setFeedbackHovered($0) }
                                    .transition(.move(edge: .bottom).combined(with: .opacity))
                                }
                            }
                        }
                        .padding(.bottom, isCanvasView ? 58 : 16)
                        .padding(.trailing, 16)
                        .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
                        .zIndex(40)
                    }
                }
                .animation(NetlasTheme.Motion.panel, value: store.transientFeedback)
                .animation(NetlasTheme.Motion.panel, value: showUpdateToast)
                .animation(NetlasTheme.Motion.panel, value: updateInfo?.id)
            }
            .animation(NetlasTheme.Motion.panel, value: store.transientFeedback)
            .frame(minWidth: 560, minHeight: 500)
        }
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .toolbarTitleDisplayMode(.inline)
        .frame(minWidth: 1100, minHeight: 700)
        .environment(\.showOnboardingTour, bindableStore.showOnboardingSheet)
        .onExitCommand {
            if store.pendingNewNodeDraft != nil {
                store.cancelNewNodeDraft()
            } else {
                store.closeInspector()
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("视图", selection: workspaceViewSelection) {
                    ForEach(AppView.workspaceViews) { view in
                        Label(view.title, systemImage: view.systemImage)
                            .tag(Optional(view))
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .onboardingTourAnchor(.viewSwitcher)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.openAIWorkbench(lockingProjectID: store.focusedProjectID)
                } label: {
                    Label("AI 录入", systemImage: "sparkles")
                }
                .help("打开 AI 智能识别工作台（支持拖入 PDF/Excel/发票/截图，⌘⇧I）")

                Button {
                    store.showQuickJump = true
                } label: {
                    Label("快速定位", systemImage: "magnifyingglass")
                }
                .help("快速定位（⌘K）")
                .onboardingTourAnchor(.quickJump)

                Menu {
                    Button {
                        store.showNewProjectSheet = true
                    } label: {
                        Label("\(store.vocabulary.newProjectTitle)…", systemImage: "folder.badge.plus")
                    }

                    Button {
                        _ = store.requestNewNode()
                    } label: {
                        Label("新建节点…", systemImage: "plus.circle")
                    }
                    .disabled(store.data.projects.isEmpty)
                } label: {
                    Label("新建", systemImage: "plus")
                }
                .help("新建（⌘N）")
                .onboardingTourAnchor(.new)

                InspectorToggleButton(store: store, lastInspectorNodeID: $lastInspectorNodeID)
                    .onboardingTourAnchor(.inspector)
            }
        }
        .onChange(of: currentView) { _, newValue in
            UserDefaults.standard.set(newValue.rawValue, forKey: "netlas.lastView")
            if AppView.workspaceViews.contains(newValue) {
                lastWorkspaceView = newValue
            }
        }
        .onChange(of: store.selectedNodeID) { _, newValue in
            if newValue != nil, store.pendingNewNodeDraft != nil {
                store.cancelNewNodeDraft()
            }
        }
        .onChange(of: store.requestedView) { _, _ in
            consumeRequestedView()
        }
        .onChange(of: store.requestReturnToWorkspace) { _, _ in
            consumeRequestedView()
        }
        .onChange(of: store.toggleInspectorTrigger) { _, _ in
            toggleInspector()
        }
        .onAppear {
            (NSApp.delegate as? NetlasAppDelegate)?.onWillTerminate = {
                store.flushPendingSave()
            }
            applyDebugLaunchArgs()
            restoreWindowSize()
            updater.startAutoCheckTimer()
            handleUpdateStateChange(updater.state)
            store.startAlarmTicker()
            if onboardingVersion < 1, !shouldSkipOnboarding {
                currentView = .network
                store.showOnboardingSheet = true
            }
            if demoUpdateInfo != nil {
                showUpdateToast = true
            }
            if let upgraded = updater.consumeUpgradedVersionIfNeeded() {
                store.showFeedback(
                    icon: "sparkles",
                    tint: .accentColor,
                    message: "Netlas \(upgraded) 已更新",
                    action: .openChangelog,
                    duration: 8.0
                )
            }
            consumeRequestedView()
            if store.isAIWorkbenchPresented {
                syncAIFloatingPanelVisibility()
            }
            if store.didFallbackToSeed { showSeedAlert = true }
        }
        .onDisappear {
            aiFloatingPanel.dismiss()
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
            saveWindowSize(newSize)
        }
        .sheet(isPresented: $bindableStore.showNewProjectSheet) {
            ProjectEditorSheet(store: store)
        }
        .sheet(item: editingProjectBinding) { project in
            ProjectEditorSheet(store: store, project: project)
        }
        .sheet(isPresented: $bindableStore.showWorkspaceSettings) {
            WorkspaceSettingsSheet(store: store, initialTab: store.workspaceSettingsTab)
                .environmentObject(updater)
        }
        .sheet(item: $bindableStore.pendingLedgerImport) { payload in
            CaseLedgerImportSheet(store: store, payload: payload)
        }
        .onChange(of: store.isAIWorkbenchPresented) { _, _ in
            syncAIFloatingPanelVisibility()
        }
        .onChange(of: store.safetyBannerMessage) { _, _ in
            safetyBannerDismissed = false
        }
        .onChange(of: updater.state) { _, newState in
            handleUpdateStateChange(newState)
        }
        .confirmationDialog(
            "删除这个节点？",
            isPresented: deleteDialogBinding,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) {
                if let id = store.pendingDeleteNodeID { store.deleteNode(id) }
                store.pendingDeleteNodeID = nil
            }
            Button("取消", role: .cancel) { store.pendingDeleteNodeID = nil }
        } message: {
            Text("关联该节点的连线与提醒将被一并移除，子节点将变为顶层节点。可使用 ⌘Z 撤销。")
        }
        .workspaceResetDialogs(
            store: store,
            showDemo: $bindableStore.pendingDemoReset,
            showClear: $bindableStore.pendingClearWorkspace
        )
        .alert("数据文件损坏", isPresented: $showSeedAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("已回退到种子数据，旧文件未被覆盖。")
        }
        .overlay {
            if store.showQuickJump {
                QuickJumpOverlay(store: store)
                    .transition(.opacity)
                    .zIndex(10)
            }
        }
        .overlay {
            if bindableStore.showOnboardingSheet {
                OnboardingTourView(
                    store: store,
                    anchors: onboardingAnchors,
                    isPresented: $bindableStore.showOnboardingSheet
                )
                .transition(.opacity)
                .zIndex(60)
            }
        }
        .animation(.snappy(duration: 0.16), value: store.showQuickJump)
        .animation(.snappy(duration: 0.18), value: bindableStore.showOnboardingSheet)
        .onPreferenceChange(OnboardingTourAnchorKey.self) { anchors in
            onboardingAnchors = anchors
        }
    }

    private var ambientAIDropOverlay: some View {
        let focusedProject = store.focusedProjectID.flatMap { store.project(with: $0) }
        let caption = focusedProject.map { "松手即由 AI 识别并归入「\($0.name)」" }
            ?? "松手即由 AI 自动识别 · 文本 / 截图 / 文档"

        return ZStack(alignment: .top) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.accentColor.opacity(0.04))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.68), lineWidth: 2)
                }
                .padding(8)

            HStack(spacing: NetlasTheme.Space.s8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                Text(caption)
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
            .padding(.top, NetlasTheme.Layout.floatingToolbarHeight + 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }

    /// 视图注册唯一入口：新增视图在这里加一分支（见 AppView.swift）。
    @ViewBuilder
    private var detailView: some View {
        switch currentView {
        case .inbox:
            DeadlineInboxView(store: store)
        case .network:
            NetworkGraphView(store: store)
        case .gantt:
            GanttView(store: store)
        case .list:
            NodeListView(store: store)
        case .relation:
            RelationGraphView(store: store)
        case .persons:
            PersonLibraryView(store: store)
        case .activity:
            ActivityLogView(store: store)
        }
    }

    private var workspaceViewSelection: Binding<AppView?> {
        Binding(
            get: { AppView.workspaceViews.contains(currentView) ? currentView : nil },
            set: { newValue in
                if let newValue { currentView = newValue }
            }
        )
    }

    private func syncAIFloatingPanelVisibility() {
        // 避免在 SwiftUI NSHostingView.layout / NSDisplayCycleFlush 期间同步创建或置顶 NSPanel。
        DispatchQueue.main.async {
            if store.isAIWorkbenchPresented {
                let anchor = hostWindow ?? NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible })
                aiFloatingPanel.present(store: store, updater: updater, anchorWindow: anchor)
            } else {
                aiFloatingPanel.dismiss()
            }
        }
    }

    private func consumeRequestedView() {
        if store.requestReturnToWorkspace {
            currentView = lastWorkspaceView
            store.requestReturnToWorkspace = false
            store.requestedView = nil
        } else if let view = store.requestedView {
            currentView = view
            store.requestedView = nil
        }
    }

    private var isCanvasView: Bool {
        currentView == .gantt || currentView == .network || currentView == .relation
    }

    /// 截图/性能/种子数据模式不弹首次引导，避免污染自动化画面。
    private var shouldSkipOnboarding: Bool {
        let args = ProcessInfo.processInfo.arguments
        return args.contains("-useSeed")
            || args.contains("-skipOnboarding")
            || args.contains("-initialView")
            || args.contains("-windowSize")
            || args.contains("-appearance")
            || args.contains("-perfLedger")
            || args.contains("-perfScroll")
            || args.contains("-demoNewNodeSheet")
            || args.contains("-demoNewNodeDrawer")
            || args.contains("-demoUpdateToast")
            || args.contains("-demoUpdateTab")
    }

    private var activeUpdateInfo: ReleaseInfo? {
        guard showUpdateToast else { return nil }
        if let demoUpdateInfo, dismissedUpdateVersion != demoUpdateInfo.version {
            return demoUpdateInfo
        }
        if case .available(let info) = updater.state, dismissedUpdateVersion != info.version {
            return info
        }
        return nil
    }

    private func handleUpdateStateChange(_ state: UpdateState) {
        switch state {
        case .available(let info):
            if dismissedUpdateVersion != info.version {
                showUpdateToast = true
            }
        case .upToDate(let current):
            showUpdateToast = false
            store.showFeedback(
                icon: "checkmark.circle.fill",
                tint: NetlasTheme.Semantic.info.foreground,
                message: "当前已是最新版本 \(current)",
                canUndo: false,
                duration: 3.0
            )
        case .error(let message):
            showUpdateToast = false
            store.showFeedback(
                icon: "exclamationmark.triangle.fill",
                tint: NetlasTheme.Semantic.warning.foreground,
                message: "检查更新失败：\(message)",
                canUndo: false,
                duration: 4.0
            )
        default:
            showUpdateToast = false
        }
    }

    private var editingProjectBinding: Binding<Project?> {
        Binding(
            get: { store.editingProjectID.flatMap { store.project(with: $0) } },
            set: { if $0 == nil { store.editingProjectID = nil } })
    }

    /// 工具栏按钮与菜单 ⌘⌥I 共用的 Inspector 显隐逻辑。
    private func toggleInspector() {
        Self.performInspectorToggle(store: store, lastInspectorNodeID: &lastInspectorNodeID)
    }

    fileprivate static func performInspectorToggle(
        store: AppStore,
        lastInspectorNodeID: inout UUID?
    ) {
        if store.isInspectorOpen {
            lastInspectorNodeID = store.selectedNodeID
            store.closeInspector()
            return
        }
        if let id = lastInspectorNodeID,
           let node = store.node(with: id),
           store.focusedProjectID == nil || node.projectID == store.focusedProjectID {
            store.selectedNodeID = id
        } else if let focusedID = store.focusedProjectID,
                  store.project(with: focusedID) != nil {
            store.openCaseDossier(focusedID)
        } else if let fallbackCase = store.scopedProjects.first ?? store.activeProjects.first {
            store.openCaseDossier(fallbackCase.id)
        }
    }

    private var deleteDialogBinding: Binding<Bool> {
        Binding(
            get: { store.pendingDeleteNodeID != nil },
            set: { if !$0 { store.pendingDeleteNodeID = nil } })
    }

    // MARK: - 调试启动参数（截图验证用，对正常使用无害）

    private func applyDebugLaunchArgs() {
        if let argAppearance {
            NSApp.appearance = NSAppearance(named: argAppearance == "dark" ? .darkAqua : .aqua)
        }
        if let rawTab = Self.argValue("-openSettingsTab"), let tab = Int(rawTab), (0...4).contains(tab) {
            store.workspaceSettingsTab = tab
            store.showWorkspaceSettings = true
        }
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-openAIWorkbench") {
            store.openAIWorkbench(lockingProjectID: store.focusedProjectID)
        }
        if args.contains("-useSeed"), Self.argValue("-demoUpdateTab") == "YES" {
            store.workspaceSettingsTab = 3
            store.showWorkspaceSettings = true
        }
        if let argSelectNode,
           store.selectedNodeID == nil,
           let node = store.data.nodes.first(where: { $0.title.contains(argSelectNode) }) {
            store.selectedNodeID = node.id
        }
    }

    // MARK: - 窗口大小记忆（@AppStorage）

    private func restoreWindowSize() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
                ?? NSApp.mainWindow
                ?? NSApp.windows.first
            else { return }
            var frame = window.frame
            let newSize = argWindowSize ?? NSSize(width: storedWidth, height: storedHeight)
            frame.origin.y += frame.size.height - newSize.height
            frame.size = newSize
            // 钳制进屏幕可见区域：恢复的尺寸若比屏幕宽（换过显示器/测试尺寸），
            // 窗口会探出屏幕外，工具栏右端和正文都会被切（v2 实拍发现）。
            let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? frame
            if frame.width > visible.width { frame.size.width = visible.width }
            if frame.height > visible.height { frame.size.height = visible.height }
            if argWindowSize != nil {
                frame.origin.x = visible.midX - frame.width / 2
            }
            frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
            window.setFrame(frame, display: true, animate: false)
        }
    }

    private func saveWindowSize(_ size: CGSize) {
        // 测试尺寸（-windowSize）不写入记忆，避免污染用户自己的窗口尺寸偏好
        guard argWindowSize == nil else { return }
        guard size.width >= 1100, size.height >= 700 else { return }
        // 防抖（性能修复，2026-12-06）：拖动改窗口尺寸时 preference 会连续回调，
        // 若每次都写 @AppStorage，等于每帧让整个三栏界面重渲染一遍——拖动必卡。
        // 改为取消上一个待写任务，尺寸停稳 400ms 后才真正写盘。
        windowSizeSaveTask?.cancel()
        let width = size.width
        let height = size.height
        windowSizeSaveTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            if abs(width - storedWidth) > 2 || abs(height - storedHeight) > 2 {
                storedWidth = width
                storedHeight = height
            }
        }
    }
}

/// 顶栏通知条容器（闹钟提醒 + 安全写保护提示）：作为独立叶子视图观察 `selectedNodeID` 以动态避让 Inspector，
/// 并位于 `detailView` 上方以推压布局，绝不遮挡甘特周头、列表筛选栏或关系图谱控制条。
private struct DetailTopBanners: View {
    let store: AppStore
    @Binding var safetyBannerDismissed: Bool

    private var activeSafetyMessage: String? {
        guard !safetyBannerDismissed else { return nil }
        return store.safetyBannerMessage
    }

    var body: some View {
        let hasAlarm = !store.activeAlarms.isEmpty
        if hasAlarm || activeSafetyMessage != nil {
            VStack(spacing: NetlasTheme.Space.s6) {
                if hasAlarm {
                    AlarmOverlayBanner(store: store)
                }
                if let message = activeSafetyMessage {
                    safetyBanner(message)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s12)
            .padding(.top, NetlasTheme.Space.s4)
            .frame(maxWidth: .infinity, alignment: .center)
            .inspectorTrailingPadding(isOpen: store.isInspectorOpen)
        }
    }

    private func safetyBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: NetlasTheme.Space.s8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(NetlasTheme.Semantic.warning.foreground)

            Text(message)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(NetlasTheme.Text.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: NetlasTheme.Space.s6)

            if store.didFallbackToSeed {
                Button("开始新数据") {
                    store.adoptCurrentStateAfterSafetyUnlock()
                }
                .controlSize(.small)
            }

            Button("备份目录") {
                store.openBackupsFolder()
            }
            .controlSize(.small)

            Button {
                safetyBannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 4,
                verticalPadding: 4
            ))
            .help("暂时隐藏提示")
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .background(
            NetlasTheme.Surface.surfaceRaised,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.accent(NetlasTheme.Semantic.warning.foreground), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
    }
}

/// 把窗口标题栏配置为透明、无分隔线、内容延伸至标题栏下方（macOS 26 Liquid Glass 浮动工具栏）。
private struct WindowConfigurator: NSViewRepresentable {
    var onResolveWindow: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { configureIfNeeded(view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            configureIfNeeded(window)
        } else {
            DispatchQueue.main.async { configureIfNeeded(nsView.window) }
        }
    }

    private func configureIfNeeded(_ window: NSWindow?) {
        guard let window else { return }
        if let onResolveWindow {
            DispatchQueue.main.async { onResolveWindow(window) }
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
    }
}

/// Inspector 滑入/滑出宿主本身唯一读取 `selectedNodeID` 的叶子视图：
/// ContentView.body / NavigationSplitView / SidebarView 不再因点选节点而重算。
private struct InspectorSlideBridge: View {
    let store: AppStore
    @Binding var lastInspectorNodeID: UUID?
    @AppStorage(InspectorLayoutMetrics.widthStorageKey)
    private var inspectorWidth: Double = InspectorLayoutMetrics.defaultWidth

    var body: some View {
        InspectorSlideHost(
            store: store,
            selectedNodeID: store.selectedNodeID,
            pendingNewNodeDraft: store.pendingNewNodeDraft,
            dossierProjectID: store.dossierProjectID,
            width: InspectorLayoutMetrics.clampedWidth(inspectorWidth),
            onWidthCommit: { finalWidth in
                inspectorWidth = Double(InspectorLayoutMetrics.clampedWidth(finalWidth))
            }
        )
        .onChange(of: store.selectedNodeID) { _, newValue in
            guard let newValue else { return }
            lastInspectorNodeID = newValue
        }
    }
}

/// 工具栏「详情与卷宗概览」叶子按钮：只在点击动作内读取选中态，不把观察依赖带进 ContentView.body。
private struct InspectorToggleButton: View {
    let store: AppStore
    @Binding var lastInspectorNodeID: UUID?

    var body: some View {
        Button {
            ContentView.performInspectorToggle(store: store, lastInspectorNodeID: &lastInspectorNodeID)
        } label: {
            Label("详情与卷宗概览（⌘⌥I）", systemImage: "sidebar.trailing")
        }
        .help("详情与卷宗概览（⌘⌥I）")
    }
}
