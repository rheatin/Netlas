import SwiftUI

enum OnboardingTourAnchor: String {
    case viewSwitcher
    case sidebarFilters
    case multiSelect
    case caseSets
    case ledger
    case quickJump
    case new
    case inspector
    case reminders
    case settings
}

struct OnboardingTourAnchorKey: PreferenceKey {
    static var defaultValue: [String: CGRect] { [:] }

    static func reduce(
        value: inout [String: CGRect],
        nextValue: () -> [String: CGRect]
    ) {
        value.merge(nextValue()) { $1 }
    }
}

/// 引导完成标记的唯一出处：写入后冷启动不再自动弹出。
enum OnboardingTourStorage {
    static let versionKey = "netlas.onboardingVersion"

    static func markCompleted() {
        UserDefaults.standard.set(1, forKey: versionKey)
    }
}

private struct OnboardingTourEnvironmentKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var showOnboardingTour: Bool {
        get { self[OnboardingTourEnvironmentKey.self] }
        set { self[OnboardingTourEnvironmentKey.self] = newValue }
    }
}

extension View {
    func onboardingTourAnchor(_ anchor: OnboardingTourAnchor?) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: OnboardingTourAnchorKey.self,
                    value: anchor.map {
                        [$0.rawValue: proxy.frame(in: .global)]
                    } ?? [:]
                )
            }
        }
    }
}

private enum OnboardingTourStep: String, CaseIterable, Identifiable {
    case ledger
    case viewSwitcher
    case new
    case sidebarFilters
    case multiSelect
    case caseSets
    case quickJump
    case inspector
    case reminders
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .viewSwitcher: return "切换四种工作视图"
        case .sidebarFilters: return "从筛选开始"
        case .multiSelect: return "按住 ⌘ 多选案件"
        case .caseSets: return "多选保存成「案件集」"
        case .ledger: return "导入 / 导出台账"
        case .quickJump: return "快速找到任何内容"
        case .new: return "随手新建"
        case .inspector: return "打开节点详情"
        case .reminders: return "总览提醒与期限"
        case .settings: return "备份、更新与引导"
        }
    }

    var message: String {
        switch self {
        case .viewSwitcher:
            return "网络图、时间轴、列表、关系图谱共用同一案件范围。"
        case .sidebarFilters:
            return "先搜索，再用「筛选」（时间、人员、状态、维度）和「仅待办」收窄右侧视图。"
        case .multiSelect:
            return "按住 ⌘ 逐个点案件即加入多选，再点一次取消；也可点「多选」进入多选模式。单击其他案件回到单案。"
        case .caseSets:
            return "按住 ⌘ 点选要归组的案件，再点下方「保存为案件集…」命名；之后在「工作台」一键打开，右侧只显示组内案件。"
        case .ledger:
            return "从「台账」导出标准四表规范化台账（汇报精简版 / 全量归档版），或从旧版手工台账 (.xlsx) 一次性结构化迁移导入。入口也在设置、菜单栏与空白欢迎页。"
        case .quickJump:
            return "⌘K 搜索案件、人员、节点和文档。"
        case .new:
            return "快速创建节点，或新建案件/工作流。"
        case .inspector:
            return "选中节点后点这里查看、编辑完整详情。"
        case .reminders:
            return "逾期、临期和待办会集中显示在这里。"
        case .settings:
            return "在这里管理备份、更新，并随时重新打开引导。"
        }
    }

    var placement: AnchorPlacement {
        switch self {
        case .viewSwitcher, .quickJump, .new, .inspector: return .top
        case .sidebarFilters, .multiSelect, .caseSets, .ledger: return .trailing
        case .reminders, .settings: return .trailing
        }
    }
}

private enum AnchorPlacement {
    case top
    case trailing
}

/// 冷启动点按式引导：真实按钮高亮、其余界面压暗，旁侧出现单行操作说明。
struct OnboardingTourView: View {
    let store: AppStore
    let anchors: [String: CGRect]
    @Binding var isPresented: Bool
    @State private var stepIndex: Int

    init(
        store: AppStore,
        anchors: [String: CGRect],
        isPresented: Binding<Bool>
    ) {
        self.store = store
        self.anchors = anchors
        _isPresented = isPresented
        let args = ProcessInfo.processInfo.arguments
        let requestedStep = args.firstIndex(of: "-tourStep").flatMap { index in
            index + 1 < args.count ? Int(args[index + 1]) : nil
        } ?? 0
        _stepIndex = State(
            initialValue: min(max(0, requestedStep), OnboardingTourStep.allCases.count - 1)
        )
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                let step = OnboardingTourStep.allCases[stepIndex]
                if let frame = localFrame(for: step, in: proxy) {
                    // 侧栏控件贴着窗口左缘：外扩 7pt 会越过覆盖层边界，圆角被裁成直边。
                    // 先把外扩框整体夹回内容区，遮罩/光环/连接线/卡片统一用这个框。
                    let highlight = highlightFrame(for: frame, in: proxy.size)
                    SpotlightMask(target: highlight)
                    SpotlightRing(target: highlight)
                        .allowsHitTesting(false)
                    TourConnector(
                        target: highlight,
                        card: cardRect(for: step, around: highlight, in: proxy),
                        pointsRight: step.placement == .trailing
                    )
                    .allowsHitTesting(false)
                    tourCard(for: step, around: highlight, in: proxy)
                } else {
                    Color.black.opacity(0.62)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {}
                    fallbackCard(for: step, in: proxy)
                }
            }
        }
    }

    private func tourCard(
        for step: OnboardingTourStep,
        around frame: CGRect,
        in proxy: GeometryProxy
    ) -> some View {
        let rect = cardRect(for: step, around: frame, in: proxy)

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(stepIndex + 1) / \(OnboardingTourStep.allCases.count)")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("跳过", action: finish)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }

            Text(step.title)
                .font(.system(size: 15, weight: .semibold))

            Text(step.message)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("上一步") {
                    stepIndex = max(0, stepIndex - 1)
                }
                .disabled(stepIndex == 0)

                Spacer()

                Button(stepIndex == OnboardingTourStep.allCases.count - 1 ? "完成" : "下一步") {
                    if stepIndex == OnboardingTourStep.allCases.count - 1 {
                        finish()
                    } else {
                        stepIndex += 1
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
        // 高度由内容撑开（上/下留白一致），不再固定 168pt 导致底部大片空白。
        .frame(width: rect.width, alignment: .topLeading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
        .offset(x: rect.minX, y: rect.minY)
    }

    private func fallbackCard(for step: OnboardingTourStep, in proxy: GeometryProxy) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("\(stepIndex + 1) / \(OnboardingTourStep.allCases.count)")
                    .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer()
                Button("跳过", action: finish)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
            Text(step.title)
                .font(.system(size: 15, weight: .semibold))
            Text(step.message)
                .font(NetlasTheme.TypeScale.bodySmall)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("上一步") {
                    stepIndex = max(0, stepIndex - 1)
                }
                .disabled(stepIndex == 0)

                Spacer()

                Button(stepIndex == OnboardingTourStep.allCases.count - 1 ? "完成" : "下一步") {
                    if stepIndex == OnboardingTourStep.allCases.count - 1 {
                        finish()
                    } else {
                        stepIndex += 1
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.45), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.25), radius: 18, y: 8)
        .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
    }

    private func localFrame(
        for step: OnboardingTourStep,
        in proxy: GeometryProxy
    ) -> CGRect? {
        let target = anchors[step.rawValue]
        guard let target else { return nil }
        let origin = proxy.frame(in: .global).origin
        let raw = CGRect(
            x: target.minX - origin.x,
            y: target.minY - origin.y,
            width: target.width,
            height: target.height
        )
        // 横向夹回内容区（侧栏控件贴窗口左缘，越界会把圆角裁成直边）；
        // 纵向不夹：工具栏按钮位于内容区之上，覆盖层本身不裁切，
        // 负 y 正好把聚光框画在标题栏上，这是原来正确的手感。
        return CGRect(
            x: min(max(0, raw.minX), max(0, proxy.size.width - raw.width)),
            y: raw.minY,
            width: raw.width,
            height: raw.height
        )
    }

    /// 聚光框在目标外侧留 7pt 呼吸空间；贴边时把整框夹回内容区，
    /// 否则越界部分被覆盖层裁掉，左侧圆角会变成直边。
    private func highlightFrame(for target: CGRect, in size: CGSize) -> CGRect {
        var rect = target.insetBy(dx: -7, dy: -7)
        rect.size.width = min(rect.width, size.width)
        // 横向：贴窗口左/右缘时整体夹回，否则圆角被窗口裁掉。
        if rect.minX < 0 { rect.origin.x = 0 }
        if rect.maxX > size.width { rect.origin.x = size.width - rect.width }
        // 纵向：只夹下沿（内容底 == 窗口底）；上方工具栏区域可以正常绘制，不能往下夹。
        if rect.maxY > size.height { rect.origin.y = size.height - rect.height }
        return rect
    }

    private func cardRect(
        for step: OnboardingTourStep,
        around target: CGRect,
        in proxy: GeometryProxy
    ) -> CGRect {
        let cardWidth: CGFloat = 330
        // 卡片高度改为跟内容自适应：这里的高度只用于「不跑出屏幕」的下沿夹紧，
        // 取一个够用的上限值，避免长文案的卡片溢出到窗口外。
        let maxCardHeight: CGFloat = 216
        let gap: CGFloat = 34
        let leading = step.placement == .trailing
            ? target.maxX + gap
            : target.midX - cardWidth / 2
        let top = step.placement == .trailing
            ? target.minY
            : target.maxY + gap
        return CGRect(
            x: min(max(18, leading), max(18, proxy.size.width - cardWidth - 18)),
            y: min(max(18, top), max(18, proxy.size.height - maxCardHeight - 18)),
            width: cardWidth,
            height: maxCardHeight
        )
    }

    private func finish() {
        OnboardingTourStorage.markCompleted()
        isPresented = false
    }
}

/// 挖空当前目标的深色遮罩。even-odd 填充保留目标区域真实亮度。
private struct SpotlightMask: View {
    let target: CGRect

    var body: some View {
        Canvas { context, size in
            var path = Path(CGRect(origin: .zero, size: size))
            path.addRoundedRect(
                in: target,
                cornerSize: CGSize(width: 12, height: 12)
            )
            context.fill(
                path,
                with: .color(.black.opacity(0.66)),
                style: FillStyle(eoFill: true)
            )
        }
        .contentShape(Rectangle())
        .onTapGesture {}
    }
}

private struct SpotlightRing: View {
    let target: CGRect

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.accentColor.opacity(0.08))
            }
            .frame(width: target.width, height: target.height)
            .shadow(color: Color.accentColor.opacity(0.55), radius: 10)
            .position(x: target.midX, y: target.midY)
    }
}

private struct TourConnector: View {
    let target: CGRect
    let card: CGRect
    let pointsRight: Bool

    var body: some View {
        Canvas { context, size in
            let clampedStartY = min(max(12, target.midY), max(12, size.height - 12))
            let start = pointsRight
                ? CGPoint(x: target.maxX + 9, y: clampedStartY)
                : CGPoint(x: target.midX, y: target.maxY + 9)
            let clampedCardAnchorY = min(
                max(card.minY + 28, clampedStartY),
                min(card.maxY - 28, card.minY + 132)
            )
            let end = pointsRight
                ? CGPoint(x: card.minX, y: clampedCardAnchorY)
                : CGPoint(x: min(max(card.minX + 24, target.midX), card.maxX - 24), y: card.minY)

            var line = Path()
            line.move(to: start)
            line.addLine(to: end)
            context.stroke(
                line,
                with: .color(Color.accentColor.opacity(0.85)),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 4])
            )

            context.fill(
                Path(ellipseIn: CGRect(x: start.x - 4.5, y: start.y - 4.5, width: 9, height: 9)),
                with: .color(Color.accentColor)
            )

            var arrow = Path()
            if pointsRight {
                arrow.move(to: CGPoint(x: start.x - 7, y: start.y))
                arrow.addLine(to: CGPoint(x: start.x + 1, y: start.y - 5))
                arrow.addLine(to: CGPoint(x: start.x + 1, y: start.y + 5))
            } else {
                arrow.move(to: CGPoint(x: start.x, y: start.y - 7))
                arrow.addLine(to: CGPoint(x: start.x - 5, y: start.y + 1))
                arrow.addLine(to: CGPoint(x: start.x + 5, y: start.y + 1))
            }
            arrow.closeSubpath()
            context.fill(arrow, with: .color(Color.accentColor))
        }
    }
}
