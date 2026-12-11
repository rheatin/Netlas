import SwiftUI
import UserNotifications

/// 偏好设置：行业模板、数据备份 / ICS 导出、非 App Store 更新。
struct WorkspaceSettingsSheet: View {
    let store: AppStore
    @ObservedObject private var scheduler: ReminderScheduler
    @EnvironmentObject var updater: UpdateService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var selectedTab = 0
    @State private var showDemoConfirm = false
    @State private var showClearConfirm = false
    @State private var backupStatus: String?

    init(store: AppStore, initialTab: Int = 0) {
        self.store = store
        self.scheduler = store.reminderScheduler
        _selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            Picker("设置分类", selection: $selectedTab) {
                Text("行业模板").tag(0)
                Text("通知与闹钟").tag(1)
                Text("数据备份与导出").tag(2)
                Text("软件更新").tag(3)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 20)
            .padding(.vertical, 12)

            Divider()

            Group {
                switch selectedTab {
                case 0: templateTab
                case 1: notificationsTab
                case 2: backupTab
                default: updateTab
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            HStack {
                Spacer()
                Button("完成") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 11)
        }
        .frame(width: 560, height: 660)
        .background(WarmCanvasBackground())
        .confirmationDialog(
            "载入当前行业示范数据？",
            isPresented: $showDemoConfirm,
            titleVisibility: .visible
        ) {
            Button("替换为示范数据", role: .destructive) {
                store.loadDemoDataForCurrentTemplate()
                backupStatus = "已载入「\(store.data.workspaceTemplate.title)」示范数据"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前所有\(store.vocabulary.projectNoun)、节点、关联与提醒将被示范数据替换。可使用 ⌘Z 撤销。")
        }
        .confirmationDialog(
            "清空为空白工作区？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空并回到空白页", role: .destructive) {
                store.resetToEmptyWorkspace()
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清空当前所有\(store.vocabulary.projectNoun)、节点与关联，保留「\(store.data.workspaceTemplate.title)」行业模板与每日自动备份。可使用 ⌘Z 撤销。")
        }
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("偏好设置")
                    .font(.system(size: 18, weight: .semibold))
                Text("行业词汇、流程模板、备份与更新")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                dismiss()
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(320))
                    // 第一步高亮的是顶部视图切换器：先回到有该工具栏的工作视图，
                    // 否则停在提醒总览/人员库时锚点不存在，只能退化成兜底卡片。
                    store.requestedView = .network
                    store.showOnboardingSheet = true
                }
            } label: {
                Label("新手引导", systemImage: "sparkles")
            }
            .controlSize(.small)
            .help("重新查看导入、案件集与四个视图的完整引导")
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("关闭设置")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Template

    private var templateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("选择行业后，界面名词、期限标签、文档分类与提醒模板会立即切换；既有数据完整保留。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                    spacing: 10
                ) {
                    ForEach(WorkspaceTemplate.allCases) { template in
                        templateCard(template)
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("当前：\(store.data.workspaceTemplate.title)")
                            .font(.system(size: 12, weight: .semibold))
                        Text("\(store.vocabulary.projectNoun) / \(store.vocabulary.codeLabel) / \(store.vocabulary.hardDeadlineLabel)")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("清空为空白工作区…") {
                        showClearConfirm = true
                    }
                    .controlSize(.small)
                    .disabled(store.data.projects.isEmpty)
                    Button("载入当前行业示范数据…") {
                        showDemoConfirm = true
                    }
                    .controlSize(.small)
                }
                .padding(.top, 2)
            }
            .padding(20)
        }
    }

    private func templateCard(_ template: WorkspaceTemplate) -> some View {
        let selected = store.data.workspaceTemplate == template
        let vocabulary = template.vocabulary

        return Button {
            store.applyWorkspaceTemplate(template)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 7) {
                    Image(systemName: template.systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                    Text(template.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                Text(template.subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 2) {
                    termLine("称呼", vocabulary.projectNoun)
                    termLine("编号", vocabulary.codeLabel)
                    termLine("死线", vocabulary.hardDeadlineLabel)
                }
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 130, alignment: .topLeading)
            .background(
                selected ? Color.accentColor.opacity(0.08) : Color.primary.opacity(0.035),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        selected ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.16),
                        lineWidth: selected ? 1.4 : 1
                    )
            }
        }
        .buttonStyle(.plain)
    }

    private func termLine(_ label: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(label)
                .foregroundStyle(.tertiary)
            Text(value)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 9.5))
        .lineLimit(1)
    }

    // MARK: - Backup

    // MARK: - Notifications & Alarm

    private var notificationsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 11) {
                settingsCard(title: "macOS 系统通知权限", systemImage: "bell.badge.fill") {
                    HStack(spacing: 8) {
                        Text("当前状态")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        authorizationBadge
                    }

                    HStack(spacing: 8) {
                        if scheduler.authorizationStatus == .notDetermined {
                            Button("请求权限") {
                                scheduler.requestAuthorizationIfNeeded()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Button("打开系统通知设置") {
                            scheduler.openSystemNotificationSettings()
                        }
                        .controlSize(.small)
                        Button("刷新状态") {
                            scheduler.refreshAuthorizationStatus()
                        }
                        .controlSize(.small)
                        Spacer()
                    }

                    if !scheduler.canUseNotificationCenter {
                        Text("当前以命令行/测试形态运行，系统通知与 Dock 角标仅在实际 .app 包内生效。")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                settingsCard(title: "每日晨间汇总", systemImage: "sun.horizon.fill") {
                    Toggle("开启每日晨间汇总通知", isOn: $scheduler.dailyBriefingEnabled)
                        .font(.system(size: 11.5))

                    HStack(spacing: 8) {
                        Text("汇总时间")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("时", selection: $scheduler.dailyBriefingHour) {
                            ForEach(0..<24, id: \.self) { hour in
                                Text(String(format: "%02d时", hour)).tag(hour)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                        .disabled(!scheduler.dailyBriefingEnabled)

                        Picker("分", selection: $scheduler.dailyBriefingMinute) {
                            ForEach(Array(stride(from: 0, to: 60, by: 5)), id: \.self) { minute in
                                Text(String(format: "%02d分", minute)).tag(minute)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 78)
                        .disabled(!scheduler.dailyBriefingEnabled)
                    }

                    Text("「当天晨间汇总」提醒与当日到期节点会合并为 1 条晨报，避免早间多条弹窗刷屏。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                settingsCard(title: "闹钟强提醒", systemImage: "alarm.fill") {
                    Toggle("应用内闹钟播放提示音", isOn: $scheduler.alarmSoundEnabled)
                        .font(.system(size: 11.5))

                    Toggle("硬死线自动挂载 30/7/1/当日 防线与未确认升级", isOn: $scheduler.autoStatutorySafetyNet)
                        .font(.system(size: 11.5))

                    Text("切换为硬死线且尚无提醒时自动添加三级提醒，前序未确认则临期自动升格为闹钟。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("标记为「闹钟强提醒」的规则会以 macOS 时效性通知（Time Sensitive）推送，且应用运行时会在顶部停留提示，需手动确认或推迟。")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                settingsCard(title: "通知通道测试", systemImage: "paperplane.fill") {
                    HStack(spacing: 8) {
                        Button("发送测试系统通知") {
                            scheduler.sendTestNotification()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("预览应用内闹钟横幅") {
                            store.triggerSampleAlarmPreview()
                            dismiss()
                        }
                        .controlSize(.small)

                        Spacer()
                    }

                    if let feedback = scheduler.lastTestFeedback {
                        Label(feedback, systemImage: "info.circle")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            scheduler.refreshAuthorizationStatus()
        }
    }

    @ViewBuilder
    private var authorizationBadge: some View {
        switch scheduler.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            statusPill("已开启", color: .green)
        case .denied:
            statusPill("已关闭", color: .red)
        case .notDetermined:
            statusPill("未授权", color: .orange)
        @unknown default:
            statusPill("未知", color: .secondary)
        }
    }

    private func statusPill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14), in: Capsule())
    }

    private var backupTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                settingsCard(title: "案件台账（Excel .xlsx）", systemImage: "tablecells") {
                    Text("支持 16 列标准「诉讼登记 / 破产案件登记」台账双向读写，按档案号与案号自动合并去重，整批导入可 ⌘Z 撤销。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("导入案件台账 (.xlsx)…") {
                            dismiss()
                            DispatchQueue.main.async {
                                store.beginLedgerImportFromPanel()
                            }
                        }
                        Button("导出全量台账…") {
                            if let url = store.exportCaseLedgerToPanel() {
                                backupStatus = "已导出：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        }
                        .disabled(store.data.projects.isEmpty)
                        Button("仅导出在办…") {
                            if let url = store.exportCaseLedgerToPanel(projects: store.activeProjects) {
                                backupStatus = "已导出：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        }
                        .disabled(store.activeProjects.isEmpty)
                    }
                }

                settingsCard(title: "JSON 备份", systemImage: "externaldrive") {
                    Text("导出完整数据（含案件、节点、关联、提醒、文档书签与行业模板），或从备份恢复。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("导出 JSON 备份…") {
                            if let url = ExportService.exportBackupJSON(store.data) {
                                backupStatus = "已导出：\(url.lastPathComponent)"
                            } else {
                                backupStatus = "已取消导出"
                            }
                        }
                        Button("从 JSON 恢复…") {
                            if let imported = ExportService.importBackupJSON() {
                                store.importBackup(imported)
                                backupStatus = "已恢复备份（可使用 ⌘Z 撤销）"
                            } else {
                                backupStatus = "已取消或文件无法解析"
                            }
                        }
                    }
                }

                settingsCard(title: "自动安全备份", systemImage: "shield.lefthalf.filled") {
                    Text("自动安全备份目录（保留最近 10 天每日快照与升级前快照）")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("在 Finder 中打开备份目录") {
                            store.openBackupsFolder()
                        }
                        Spacer()
                        if let lastBackupURL = store.lastBackupURL {
                            Text(lastBackupURL.lastPathComponent)
                                .font(.system(size: 10))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                        }
                    }
                }

                settingsCard(title: "日历导出", systemImage: "calendar") {
                    Text("将所有未完成的硬死线与定时事项导出为 RFC 5545 .ics，可导入日历 App。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("导出重要期限到日历 (.ics)…") {
                        if let url = ExportService.exportDeadlinesICS(
                            nodes: store.data.nodes,
                            projects: store.data.projects
                        ) {
                            backupStatus = "已导出：\(url.lastPathComponent)"
                        } else {
                            backupStatus = "已取消导出"
                        }
                    }
                }

                settingsCard(title: "日历同步（系统日历）", systemImage: "calendar.badge.checkmark") {
                    Text("将法定死线节点直接写入系统日历「Netlas」：改期、改名自动同步更新；删除节点或取消法定死线时自动删除对应事件。上方 .ics 导出仍保留，适合一次性分享。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    switch store.calendarAuthState {
                    case .fullAccess:
                        HStack(spacing: 8) {
                            Label("已授权完全访问，同步已启用", systemImage: "checkmark.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("立即同步") {
                                store.syncCalendarNow()
                            }
                        }
                        if let syncDate = store.calendarLastSyncDate {
                            Text("上次同步：\(syncDate.formatted(date: .abbreviated, time: .shortened)) · 日历「Netlas」中共 \(store.calendarSyncedCount) 个事件")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    case .notDetermined:
                        Text("尚未授权日历访问。点击下方按钮后系统会弹出授权询问；允许后同步自动启用。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("请求授权并启用同步") {
                            store.requestCalendarAccess()
                        }
                    case .denied, .restricted:
                        Text("日历访问未开启，同步已暂停。请在「系统设置 → 隐私与安全性 → 日历」中允许 Netlas 完全访问。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("打开系统设置") {
                            openCalendarPrivacySettings()
                        }
                    case .writeOnly:
                        Text("当前为「仅添加事件」权限，无法更新或删除已同步的事件。请在「系统设置 → 隐私与安全性 → 日历」中改为完全访问。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("打开系统设置") {
                            openCalendarPrivacySettings()
                        }
                    }

                    if let syncError = store.calendarLastSyncError {
                        Label(syncError, systemImage: "exclamationmark.triangle")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let backupStatus {
                    Label(backupStatus, systemImage: "checkmark.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .onAppear {
            store.refreshCalendarStatus()
        }
    }

    private func openCalendarPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            openURL(url)
        }
    }

    // MARK: - Update

    private var updateTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                settingsCard(title: "软件更新（GitHub Releases）", systemImage: "arrow.triangle.2.circlepath") {
                    HStack {
                        Text("当前版本")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("v\(updater.currentVersion)")
                            .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    }

                    HStack {
                        Text("发布渠道")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(UpdateService.githubOwner)/\(UpdateService.githubRepo)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }

                    Divider()

                    Toggle("自动定时检查更新", isOn: $updater.autoCheckEnabled)
                        .font(.system(size: 11.5))

                    HStack {
                        Text("检查频率")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("检查频率", selection: $updater.autoCheckInterval) {
                            ForEach(AutoCheckInterval.allCases) { interval in
                                Text(interval.label).tag(interval)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 116)
                        .disabled(!updater.autoCheckEnabled)
                    }

                    HStack {
                        Text("上次检查")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let checked = updater.lastCheckedAt {
                            Text(DateFormats.shortWithTime.string(from: checked))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        } else {
                            Text("尚未检查")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    HStack(spacing: 8) {
                        Button("立即检查更新") {
                            updater.checkForUpdates()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)

                        Button("查看 GitHub Releases") {
                            NSWorkspace.shared.open(UpdateService.releasesPageURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }

                    updateStatusView
                }

                Text("更新包会下载到临时目录并校验 SHA-256；仅当当前 App 位于可写 .app 包内时才会原地替换并重启。")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            .padding(20)
        }
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            Label("正在检查更新…", systemImage: "arrow.triangle.2.circlepath")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        case .upToDate(let current):
            Label("已是最新版本（\(current)）", systemImage: "checkmark.seal")
                .font(.system(size: 11))
                .foregroundStyle(.green)
        case .available(let info):
            VStack(alignment: .leading, spacing: 8) {
                Label("发现新版本 \(info.version)", systemImage: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                if !info.notes.isEmpty {
                    Text(info.notes)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7))
                }
                Button("下载并安装更新") {
                    updater.downloadAndStage(info)
                }
            }
        case .downloading(let progress):
            VStack(alignment: .leading, spacing: 5) {
                Text("正在下载更新… \(Int(progress * 100))%")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                ProgressView(value: progress)
            }
        case .readyToInstall(let stagedAppURL, _):
            VStack(alignment: .leading, spacing: 8) {
                Label("更新已就绪", systemImage: "checkmark.circle")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.green)
                Button("重启完成更新") {
                    updater.installAndRelaunch(stagedAppURL: stagedAppURL)
                }
                .buttonStyle(.borderedProminent)
            }
        case .error(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.system(size: 11))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Shared chrome

    private func settingsCard<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12.5, weight: .semibold))
            content()
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        }
    }
}
