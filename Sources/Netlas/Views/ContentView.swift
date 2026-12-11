import SwiftUI
import AppKit

/// 主界面：NavigationSplitView（侧栏 + 内容区 + Inspector）。
/// 视图切换用顶部工具栏 segmented control；上次视图与窗口大小用 @AppStorage 记住。
struct ContentView: View {
    @Environment(AppStore.self) private var store
    @EnvironmentObject var updater: UpdateService

    @State private var currentView: AppView
    @State private var showSeedAlert = false
    @State private var lastInspectorNodeID: UUID?
    @State private var safetyBannerDismissed = false
    @State private var dismissedUpdateVersion: String?
    @State private var showUpdateToast = false
    @State private var onboardingAnchors: [String: CGRect] = [:]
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

    private static func argValue(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: name), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    init() {
        // 启动参数 -initialView inbox|network|gantt|list|relation 优先（截图验证用），否则恢复上次视图（首次默认提醒总览）。
        let args = ProcessInfo.processInfo.arguments
        if let index = args.firstIndex(of: "-initialView"),
           index + 1 < args.count,
           let view = AppView(rawValue: args[index + 1]) {
            _currentView = State(initialValue: view)
        } else {
            let raw = UserDefaults.standard.string(forKey: "netlas.lastView") ?? AppView.inbox.rawValue
            _currentView = State(initialValue: AppView(rawValue: raw) ?? .inbox)
        }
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
    }

    var body: some View {
        @Bindable var bindableStore = store
        // 三栏最小宽度之和必须 ≤ 窗口最小宽度 1100，否则小窗口下必有栏被压裁：
        // 侧栏 230 + 正文 560 + Inspector 280 = 1070 ≤ 1100 ✓
        NavigationSplitView {
            SidebarView(store: store, currentView: $currentView)
                .navigationSplitViewColumnWidth(min: 230, ideal: 264, max: 310)
        } detail: {
            ZStack(alignment: .trailing) {
                detailView
                    .frame(minWidth: 560, minHeight: 500)
                    .overlay(alignment: .top) {
                        VStack(spacing: 6) {
                            AlarmOverlayBanner(store: store)
                            if let message = store.safetyBannerMessage, !safetyBannerDismissed {
                                safetyBanner(message)
                            }
                        }
                        .padding(.top, 8)
                        .padding(.horizontal, 12)
                    }

                // 始终保持挂载在屏幕右侧外，开启/关闭仅走 Core Animation 层平移。
                InspectorSlideBridge(store: store, lastInspectorNodeID: $lastInspectorNodeID)
                .zIndex(6)
            }
            .clipped()
        }
        .frame(minWidth: 1100, minHeight: 700)
        .environment(\.showOnboardingTour, bindableStore.showOnboardingSheet)
        .onExitCommand {
            store.selectedNodeID = nil
        }
        .toolbar {
            if currentView != .inbox && currentView != .persons {
                ToolbarItem(placement: .principal) {
                    Picker("视图", selection: $currentView) {
                        ForEach(AppView.workspaceViews) { view in
                            Label(view.title, systemImage: view.systemImage).tag(view)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onboardingTourAnchor(.viewSwitcher)
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    store.showQuickJump = true
                } label: {
                    Label("快速定位", systemImage: "magnifyingglass")
                }
                .help("快速定位（⌘K）")
                .onboardingTourAnchor(.quickJump)

                Menu {
                    ForEach(store.activeProjects) { project in
                        Button("新建节点到 \(project.name)") {
                            _ = store.addNode(projectID: project.id)
                        }
                    }
                    Divider()
                    Button("\(store.vocabulary.newProjectTitle)…") {
                        store.showNewProjectSheet = true
                    }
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
        }
        .onChange(of: store.requestedView) { _, newValue in
            if let view = newValue {
                currentView = view
                store.requestedView = nil
            }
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
            PerfProbe.runIfRequested(store: store)
            if onboardingVersion < 1, !shouldSkipOnboarding {
                currentView = .network
                store.showOnboardingSheet = true
            }
            if let requestedView = store.requestedView {
                currentView = requestedView
                store.requestedView = nil
            }
            if store.didFallbackToSeed { showSeedAlert = true }
        }
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: WindowSizeKey.self, value: proxy.size)
            })
        .onPreferenceChange(WindowSizeKey.self) { newSize in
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
        .confirmationDialog(
            "载入律师示例数据？",
            isPresented: $bindableStore.pendingResetToSeed,
            titleVisibility: .visible
        ) {
            Button("替换为示例数据", role: .destructive) {
                store.loadLegalSeed()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前所有案件、节点、跨案关联与提醒将被替换为 4 个内置示范案件（含 1 个 2024 历史归档案件）。")
        }
        .confirmationDialog(
            "载入当前行业示范数据？",
            isPresented: $bindableStore.pendingDemoReset,
            titleVisibility: .visible
        ) {
            Button("替换为示范数据", role: .destructive) {
                store.loadDemoDataForCurrentTemplate()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前数据将被「\(store.data.workspaceTemplate.title)」示范数据替换，可使用 ⌘Z 撤销。")
        }
        .confirmationDialog(
            "清空为空白工作区？",
            isPresented: $bindableStore.pendingClearWorkspace,
            titleVisibility: .visible
        ) {
            Button("清空并回到空白页", role: .destructive) {
                store.resetToEmptyWorkspace()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空当前所有\(store.vocabulary.projectNoun)、节点与关联，保留「\(store.data.workspaceTemplate.title)」行业模板与每日自动备份。可使用 ⌘Z 撤销。")
        }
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
        .overlay(alignment: .bottom) {
            if showUpdateToast,
               case .available(let info) = updater.state,
               dismissedUpdateVersion != info.version {
                UpdateToast(
                    info: info,
                    onUpdate: {
                        store.workspaceSettingsTab = 3
                        store.showWorkspaceSettings = true
                        showUpdateToast = false
                    },
                    onLater: {
                        dismissedUpdateVersion = info.version
                        showUpdateToast = false
                    }
                )
                .padding(.horizontal, 24)
                .padding(.bottom, 18)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .zIndex(40)
            }
        }
        .animation(.snappy(duration: 0.16), value: store.showQuickJump)
        .animation(.snappy(duration: 0.18), value: bindableStore.showOnboardingSheet)
        .animation(.spring(response: 0.36, dampingFraction: 0.86), value: showUpdateToast)
        .onPreferenceChange(OnboardingTourAnchorKey.self) { anchors in
            onboardingAnchors = anchors
        }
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
        }
    }

    private func safetyBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.orange)

            Text(message)
                .font(.system(size: 11.5))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 6)

            if store.didFallbackToSeed {
                Button("开始新数据") {
                    store.unlockSafetyWriteProtection()
                    store.save()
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
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("暂时隐藏提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.10), radius: 8, y: 3)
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
    }

    private func handleUpdateStateChange(_ state: UpdateState) {
        switch state {
        case .available(let info):
            if dismissedUpdateVersion != info.version {
                showUpdateToast = true
            }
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
        if let selected = store.selectedNodeID {
            lastInspectorNodeID = selected
            store.selectedNodeID = nil
        } else if let lastInspectorNodeID,
                  store.node(with: lastInspectorNodeID) != nil {
            store.selectedNodeID = lastInspectorNodeID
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
        if let rawTab = Self.argValue("-openSettingsTab"), let tab = Int(rawTab), (0...3).contains(tab) {
            store.workspaceSettingsTab = tab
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

/// Inspector 滑入/滑出宿主本身唯一读取 `selectedNodeID` 的叶子视图：
/// ContentView.body / NavigationSplitView / SidebarView 不再因点选节点而重算。
private struct InspectorSlideBridge: View {
    let store: AppStore
    @Binding var lastInspectorNodeID: UUID?
    @AppStorage("netlas.inspectorWidth") private var inspectorWidth: Double = 344

    var body: some View {
        InspectorSlideHost(
            store: store,
            selectedNodeID: store.selectedNodeID,
            width: CGFloat(min(max(inspectorWidth, 300), 420)),
            onWidthCommit: { finalWidth in
                inspectorWidth = min(420, max(300, finalWidth))
            }
        )
        .onChange(of: store.selectedNodeID) { _, newValue in
            guard let newValue else { return }
            lastInspectorNodeID = newValue
        }
    }
}

/// 工具栏「节点详情」叶子按钮：只在点击动作内读取选中态，不把观察依赖带进 ContentView.body。
private struct InspectorToggleButton: View {
    let store: AppStore
    @Binding var lastInspectorNodeID: UUID?

    var body: some View {
        Button {
            if let selected = store.selectedNodeID {
                lastInspectorNodeID = selected
                store.selectedNodeID = nil
            } else if let lastInspectorNodeID,
                      store.node(with: lastInspectorNodeID) != nil {
                store.selectedNodeID = lastInspectorNodeID
            }
        } label: {
            Label("节点详情", systemImage: "sidebar.trailing")
        }
        .help("显示或收起节点详情")
    }
}
