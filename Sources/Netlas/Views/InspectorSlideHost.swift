import SwiftUI
import AppKit
import QuartzCore

/// Inspector 内容唯一的观察对象：关闭抽屉时不改 nodeID / dossierProjectID / mode，避免 SwiftUI 在滑出过程中重建内容。
@MainActor
final class InspectorPanelModel: ObservableObject {
    enum DrawerMode {
        case draft
        case node
        case dossier
    }

    @Published var mode: DrawerMode = .node
    @Published var nodeID: UUID?
    @Published var pendingDraft: NewNodeDraft?
    @Published var dossierProjectID: UUID?
}

/// 把 Inspector 放进独立的 NSHostingView，并用 CALayer 位移动画滑入/滑出。
/// 抽屉自身的 frame 在动画期间保持不变，因此不会触发 AttributeGraph 或 NSHostingView.layout。
struct InspectorSlideHost: NSViewRepresentable {
    let store: AppStore
    let selectedNodeID: UUID?
    let pendingNewNodeDraft: NewNodeDraft?
    let dossierProjectID: UUID?
    let width: CGFloat
    let onWidthCommit: (Double) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(store: store, width: width, onWidthCommit: onWidthCommit)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.makeContainerView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.update(
            selectedNodeID: selectedNodeID,
            pendingNewNodeDraft: pendingNewNodeDraft,
            dossierProjectID: dossierProjectID,
            width: width,
            onWidthCommit: onWidthCommit
        )
    }

    @MainActor
    final class Coordinator {
        private static let widthRange: ClosedRange<CGFloat> = InspectorLayoutMetrics.widthRange

        private let store: AppStore
        private let panelModel: InspectorPanelModel
        private var containerView: PassthroughContainerView?
        private var drawerView: InspectorDrawerView?
        private var hostingView: NSHostingView<InspectorDrawerContent>?
        private var currentWidth: CGFloat
        private var onWidthCommit: (Double) -> Void
        private var isOpen = false
        private var isResizing = false
        private var didApplyInitialSelection = false
        private var closeAnimationToken: UInt64 = 0

        init(store: AppStore, width: CGFloat, onWidthCommit: @escaping (Double) -> Void) {
            self.store = store
            self.panelModel = InspectorPanelModel()
            self.currentWidth = Self.clampedWidth(width)
            self.onWidthCommit = onWidthCommit
        }

        func makeContainerView() -> NSView {
            let container = PassthroughContainerView(frame: .zero)
            container.wantsLayer = true
            container.clipsToBounds = true
            container.layer?.masksToBounds = true
            container.layer?.backgroundColor = NSColor.clear.cgColor
            container.setAccessibilityHidden(true)

            let drawer = InspectorDrawerView(frame: .zero)
            drawer.wantsLayer = true
            drawer.layer?.backgroundColor = NSColor.clear.cgColor
            drawer.layer?.masksToBounds = false
            drawer.layer?.shadowColor = NSColor.black.cgColor
            drawer.layer?.shadowRadius = 14
            drawer.layer?.shadowOpacity = 0.14
            drawer.layer?.shadowOffset = CGSize(width: -4, height: 0)
            drawer.isHidden = true

            let hosting = NSHostingView(
                rootView: InspectorDrawerContent(store: store, panelModel: panelModel)
            )
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor

            let handle = DrawerResizeHandleView(frame: .zero)
            handle.onResize = { [weak self] proposedWidth in
                self?.resizeDrawer(to: proposedWidth)
            }
            handle.onResizeBegan = { [weak self] in
                self?.isResizing = true
            }
            handle.onResizeEnded = { [weak self] in
                guard let self else { return }
                self.isResizing = false
                self.onWidthCommit(Double(self.currentWidth))
            }

            drawer.hostingView = hosting
            drawer.resizeHandle = handle
            drawer.addSubview(hosting)
            drawer.addSubview(handle)

            container.drawerView = drawer
            container.onLayout = { [weak self] in
                self?.layoutDrawer()
            }
            container.addSubview(drawer)

            containerView = container
            drawerView = drawer
            hostingView = hosting

            layoutDrawer()
            return container
        }

        func update(
            selectedNodeID: UUID?,
            pendingNewNodeDraft: NewNodeDraft?,
            dossierProjectID: UUID?,
            width: CGFloat,
            onWidthCommit: @escaping (Double) -> Void
        ) {
            self.onWidthCommit = onWidthCommit
            if !isResizing {
                let clamped = Self.clampedWidth(width)
                if abs(clamped - currentWidth) > 0.5 {
                    currentWidth = clamped
                    layoutDrawer()
                }
            }

            let isInitialUpdate = !didApplyInitialSelection
            didApplyInitialSelection = true
            let shouldOpen = (pendingNewNodeDraft != nil || selectedNodeID != nil || dossierProjectID != nil)

            if let pendingNewNodeDraft {
                if panelModel.pendingDraft != pendingNewNodeDraft {
                    panelModel.pendingDraft = pendingNewNodeDraft
                }
                if panelModel.mode != .draft {
                    panelModel.mode = .draft
                }
                if !isOpen {
                    setOpen(true, animated: !isInitialUpdate)
                }
            } else if let selectedNodeID {
                if panelModel.pendingDraft != nil {
                    panelModel.pendingDraft = nil
                }
                if panelModel.nodeID != selectedNodeID {
                    panelModel.nodeID = selectedNodeID
                }
                if panelModel.mode != .node {
                    panelModel.mode = .node
                }
                if shouldOpen && !isOpen {
                    setOpen(true, animated: !isInitialUpdate)
                }
            } else if let dossierProjectID {
                if panelModel.pendingDraft != nil {
                    panelModel.pendingDraft = nil
                }
                if panelModel.dossierProjectID != dossierProjectID {
                    panelModel.dossierProjectID = dossierProjectID
                }
                if panelModel.mode != .dossier {
                    panelModel.mode = .dossier
                }
                if shouldOpen && !isOpen {
                    setOpen(true, animated: !isInitialUpdate)
                }
            } else if isOpen {
                setOpen(false, animated: true)
            }
        }

        private func layoutDrawer() {
            guard let containerView, let drawerView else { return }
            let bounds = containerView.bounds
            guard bounds.width > 0, bounds.height > 0 else { return }

            let drawerWidth = currentWidth
            let hiddenOffset = drawerWidth + 28

            // AppKit 约束：修改 NSView.frame 前必须先归零 layer.transform，否则会叠加旧平移导致偏移错位。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            drawerView.layer?.removeAnimation(forKey: "slideX")
            drawerView.layer?.transform = CATransform3DIdentity
            drawerView.frame = NSRect(
                x: bounds.maxX - drawerWidth,
                y: bounds.minY,
                width: drawerWidth,
                height: bounds.height
            )
            drawerView.needsLayout = true
            drawerView.layoutSubtreeIfNeeded()
            if isOpen {
                drawerView.isHidden = false
                drawerView.layer?.transform = CATransform3DIdentity
            } else {
                drawerView.layer?.transform = CATransform3DMakeTranslation(hiddenOffset, 0, 0)
                drawerView.isHidden = true
            }
            CATransaction.commit()
        }

        private func resizeDrawer(to proposedWidth: CGFloat) {
            let clamped = Self.clampedWidth(proposedWidth)
            guard abs(clamped - currentWidth) > 0.5 else { return }
            currentWidth = clamped
            layoutDrawer()
        }

        private func setOpen(_ open: Bool, animated: Bool) {
            guard isOpen != open else { return }
            isOpen = open
            closeAnimationToken &+= 1
            let token = closeAnimationToken

            containerView?.isDrawerOpen = open
            containerView?.setAccessibilityHidden(!open)

            let hiddenOffset = currentWidth + 28
            let target: CGFloat = open ? 0 : hiddenOffset
            guard let drawerView, let layer = drawerView.layer else { return }

            let presented = layer.presentation()?.transform.m41
            let from: CGFloat = {
                if drawerView.isHidden { return hiddenOffset }
                return presented ?? (open ? hiddenOffset : 0)
            }()

            if open {
                drawerView.isHidden = false
            }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: "slideX")
            layer.transform = CATransform3DMakeTranslation(target, 0, 0)
            CATransaction.commit()

            guard animated else {
                drawerView.isHidden = !open
                return
            }

            CATransaction.begin()
            CATransaction.setCompletionBlock { [weak self] in
                Task { @MainActor in
                    guard let self, self.closeAnimationToken == token, !self.isOpen else { return }
                    self.drawerView?.isHidden = true
                }
            }
            let animation = CASpringAnimation(keyPath: "transform.translation.x")
            animation.fromValue = from
            animation.toValue = target
            animation.mass = 1
            animation.stiffness = 380
            animation.damping = 34
            animation.initialVelocity = 0
            animation.duration = animation.settlingDuration
            layer.add(animation, forKey: "slideX")
            CATransaction.commit()
        }

        private static func clampedWidth(_ width: CGFloat) -> CGFloat {
            min(widthRange.upperBound, max(widthRange.lowerBound, width))
        }
    }
}

private struct InspectorDrawerContent: View {
    let store: AppStore
    @ObservedObject var panelModel: InspectorPanelModel

    var body: some View {
        Group {
            switch panelModel.mode {
            case .draft:
                if let draft = panelModel.pendingDraft {
                    NewNodeInspectorView(store: store, initialDraft: draft)
                        .id(draft.id)
                }
            case .node:
                InspectorView(store: store, nodeID: panelModel.nodeID)
            case .dossier:
                CaseDossierInspectorView(store: store, projectID: panelModel.dossierProjectID)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(NetlasTheme.Stroke.subtle)
                .frame(width: 1)
        }
    }
}

private final class InspectorDrawerView: NSView {
    weak var hostingView: NSView?
    weak var resizeHandle: NSView?

    override func layout() {
        super.layout()
        hostingView?.frame = bounds
        resizeHandle?.frame = NSRect(x: 0, y: 0, width: 6, height: bounds.height)
        layer?.shadowPath = CGPath(rect: bounds, transform: nil)
        // 柔和阴影：浅色下克制避免脏边，深色下略深以拉开与画布的层次。
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.shadowRadius = 14
        layer?.shadowOpacity = isDark ? 0.34 : 0.14
        layer?.shadowOffset = CGSize(width: -4, height: 0)
    }
}

private final class PassthroughContainerView: NSView {
    weak var drawerView: NSView?
    var isDrawerOpen = false
    var onLayout: (() -> Void)?

    override var isOpaque: Bool { false }

    override func layout() {
        super.layout()
        onLayout?()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isDrawerOpen, let drawerView else { return nil }
        let pointInSelf = superview.map { convert(point, from: $0) } ?? point
        let pointInDrawer = drawerView.convert(pointInSelf, from: self)
        guard drawerView.bounds.contains(pointInDrawer) else { return nil }
        return drawerView.hitTest(pointInSelf)
    }
}

private final class DrawerResizeHandleView: NSView {
    var onResize: ((CGFloat) -> Void)?
    var onResizeBegan: (() -> Void)?
    var onResizeEnded: (() -> Void)?

    private var dragStartX: CGFloat?
    private var dragStartWidthValue: CGFloat = 0
    private var isHovering = false
    private var trackingArea: NSTrackingArea?
    private let accentBarLayer = CALayer()

    override var isOpaque: Bool { false }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        accentBarLayer.opacity = 0
        accentBarLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
        layer?.addSublayer(accentBarLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        accentBarLayer.frame = CGRect(x: 0, y: 0, width: 2, height: bounds.height)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accentBarLayer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.65).cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseEntered(with event: NSEvent) {
        isHovering = true
        updateAccentBarVisibility()
    }

    override func mouseExited(with event: NSEvent) {
        isHovering = false
        updateAccentBarVisibility()
    }

    override func mouseDown(with event: NSEvent) {
        let drawerWidth = superview?.frame.width ?? CGFloat(InspectorLayoutMetrics.defaultWidth)
        dragStartWidthValue = max(InspectorLayoutMetrics.widthRange.lowerBound, drawerWidth)
        dragStartX = event.locationInWindow.x
        updateAccentBarVisibility()
        onResizeBegan?()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let dragStartX else { return }
        let delta = event.locationInWindow.x - dragStartX
        let proposed = dragStartWidthValue - delta
        onResize?(proposed)
    }

    override func mouseUp(with event: NSEvent) {
        dragStartX = nil
        updateAccentBarVisibility()
        onResizeEnded?()
    }

    private func updateAccentBarVisibility() {
        let show = isHovering || dragStartX != nil
        accentBarLayer.opacity = show ? 1 : 0
    }
}
