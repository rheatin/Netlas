import SwiftUI
import AppKit
import QuartzCore

/// Inspector 内容唯一的观察对象：关闭抽屉时不改 nodeID，避免 SwiftUI 在滑出过程中重建内容。
@MainActor
final class InspectorPanelModel: ObservableObject {
    @Published var nodeID: UUID?
}

/// 把 Inspector 放进独立的 NSHostingView，并用 CALayer 位移动画滑入/滑出。
/// 抽屉自身的 frame 在动画期间保持不变，因此不会触发 AttributeGraph 或 NSHostingView.layout。
struct InspectorSlideHost: NSViewRepresentable {
    let store: AppStore
    let selectedNodeID: UUID?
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
            width: width,
            onWidthCommit: onWidthCommit
        )
    }

    @MainActor
    final class Coordinator {
        private static let shadowWidth: CGFloat = 14
        private static let widthRange: ClosedRange<CGFloat> = 300...420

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

            if let selectedNodeID {
                if panelModel.nodeID != selectedNodeID {
                    panelModel.nodeID = selectedNodeID
                }
                if !isOpen {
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

            let drawerWidth = currentWidth + Self.shadowWidth
            let hiddenOffset = drawerWidth + 24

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

            let hiddenOffset = currentWidth + Self.shadowWidth + 24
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
    @ObservedObject var store: AppStore
    @ObservedObject var panelModel: InspectorPanelModel

    var body: some View {
        HStack(spacing: 0) {
            LinearGradient(
                colors: [.clear, Color.black.opacity(0.18)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(width: 14)
            .allowsHitTesting(false)

            InspectorView(store: store, nodeID: panelModel.nodeID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(Color.primary.opacity(0.10))
                        .frame(width: 1)
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private final class InspectorDrawerView: NSView {
    weak var hostingView: NSView?
    weak var resizeHandle: NSView?

    override func layout() {
        super.layout()
        hostingView?.frame = bounds
        resizeHandle?.frame = NSRect(x: 11, y: 0, width: 6, height: bounds.height)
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

    override var isOpaque: Bool { false }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        let drawerWidth = superview?.frame.width ?? 358
        dragStartWidthValue = max(300, drawerWidth - 14)
        dragStartX = event.locationInWindow.x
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
        onResizeEnded?()
    }
}
