import AppKit
import SwiftUI

private final class AIFloatingGlassPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// 原生浮动 Liquid Glass `NSPanel` 控制器：
/// 始终置顶于 Finder / 微信 / 浏览器 / ERP 之上，随队列内容在紧凑输入态与完整审核工作台间平滑伸缩。
@MainActor
final class AIFloatingPanelController: NSObject, NSWindowDelegate {
    private static let compactSize = NSSize(width: 460, height: 264)
    private static let compactMinSize = NSSize(width: 400, height: 220)
    private static let expandedSize = NSSize(width: 940, height: 640)
    private static let expandedMinSize = NSSize(width: 760, height: 520)

    private var panel: AIFloatingGlassPanel?
    private weak var store: AppStore?
    private var currentIsExpanded = false

    func present(store: AppStore, updater: UpdateService, anchorWindow: NSWindow?) {
        self.store = store
        let shouldExpand = !store.aiController.sourceItems.isEmpty || !store.aiController.proposals.isEmpty

        if let existing = panel {
            if currentIsExpanded != shouldExpand {
                setExpanded(shouldExpand, animated: existing.isVisible)
            }
            if !existing.isVisible {
                let targetFrame = initialFrame(size: existing.frame.size, anchorWindow: anchorWindow)
                existing.setFrame(targetFrame, display: true, animate: false)
            }
            existing.makeKeyAndOrderFront(nil)
            return
        }

        currentIsExpanded = shouldExpand
        let initialSize = shouldExpand ? Self.expandedSize : Self.compactSize
        let startFrame = initialFrame(size: initialSize, anchorWindow: anchorWindow)

        let floating = AIFloatingGlassPanel(
            contentRect: startFrame,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        floating.isFloatingPanel = true
        floating.level = .floating
        floating.hidesOnDeactivate = false
        // .canJoinAllSpaces 与 .moveToActiveSpace 在 AppKit 中互斥，同设会触发 -[NSWindow _validateCollectionBehavior:] 异常闪退。
        floating.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        floating.titleVisibility = .hidden
        floating.titlebarAppearsTransparent = true
        floating.titlebarSeparatorStyle = .none
        floating.isMovableByWindowBackground = true
        floating.isOpaque = false
        floating.backgroundColor = .clear
        floating.hasShadow = true
        floating.isReleasedWhenClosed = false
        floating.animationBehavior = .utilityWindow
        floating.minSize = shouldExpand ? Self.expandedMinSize : Self.compactMinSize
        floating.delegate = self
        floating.onEscape = { [weak self] in
            self?.requestClose()
        }

        floating.standardWindowButton(.closeButton)?.isHidden = true
        floating.standardWindowButton(.miniaturizeButton)?.isHidden = true
        floating.standardWindowButton(.zoomButton)?.isHidden = true

        let rootView = AIWorkbenchSheet(
            store: store,
            onRequestClose: { [weak self] in
                self?.requestClose()
            },
            onLayoutModeChange: { [weak self] isExpanded in
                self?.setExpanded(isExpanded, animated: true)
            }
        )
        .environmentObject(updater)
        .environment(\.locale, Locale(identifier: "zh_CN"))

        let hostingView = NSHostingView(rootView: rootView)
        hostingView.sizingOptions = []
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        floating.contentView = hostingView

        panel = floating
        floating.makeKeyAndOrderFront(nil)
    }

    func dismiss() {
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    func setExpanded(_ expanded: Bool, animated: Bool) {
        guard let panel, currentIsExpanded != expanded else { return }
        currentIsExpanded = expanded

        let targetSize = expanded ? Self.expandedSize : Self.compactSize
        panel.minSize = expanded ? Self.expandedMinSize : Self.compactMinSize

        // 避免在 SwiftUI NSHostingView.layout / NSDisplayCycleFlush 周期内同步重入 NSWindow.setFrame。
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentIsExpanded == expanded, let panel = self.panel else { return }
            let oldFrame = panel.frame
            let newOriginX = oldFrame.midX - targetSize.width * 0.5
            let newOriginY = oldFrame.maxY - targetSize.height
            let candidate = NSRect(origin: NSPoint(x: newOriginX, y: newOriginY), size: targetSize)
            let clamped = Self.clampedFrame(candidate, on: panel.screen ?? NSScreen.main)
            panel.setFrame(clamped, display: true, animate: animated)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if store?.isAIWorkbenchPresented == true {
            store?.isAIWorkbenchPresented = false
        }
    }

    private func requestClose() {
        if store?.isAIWorkbenchPresented == true {
            store?.isAIWorkbenchPresented = false
        }
        dismiss()
    }

    private func initialFrame(size: NSSize, anchorWindow: NSWindow?) -> NSRect {
        let screen = anchorWindow?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let origin: NSPoint
        if let anchor = anchorWindow, anchor.isVisible {
            let x = anchor.frame.midX - size.width * 0.5
            let y = anchor.frame.maxY - size.height - 96
            origin = NSPoint(x: x, y: y)
        } else {
            let x = visible.midX - size.width * 0.5
            let y = visible.maxY - size.height - 110
            origin = NSPoint(x: x, y: y)
        }
        return Self.clampedFrame(NSRect(origin: origin, size: size), on: screen)
    }

    private static func clampedFrame(_ frame: NSRect, on screen: NSScreen?) -> NSRect {
        guard let visible = screen?.visibleFrame else { return frame }
        let margin: CGFloat = 16
        let maxWidth = max(200, visible.width - margin * 2)
        let maxHeight = max(200, visible.height - margin * 2)

        var result = frame
        result.size.width = min(result.size.width, maxWidth)
        result.size.height = min(result.size.height, maxHeight)

        let minX = visible.minX + margin
        let maxX = visible.maxX - margin - result.size.width
        let minY = visible.minY + margin
        let maxY = visible.maxY - margin - result.size.height

        result.origin.x = min(max(result.origin.x, minX), max(minX, maxX))
        result.origin.y = min(max(result.origin.y, minY), max(minY, maxY))
        return result
    }
}
