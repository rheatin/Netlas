import AppKit
import SwiftUI

/// 从 SwiftUI ScrollView 背后的 NSScrollView 读取真实滚动偏移与可视区域。
///
/// macOS 26 的 `ScrollGeometry.visibleRect` 在两轴 ScrollView 中不一定等于
/// clip view 的 bounds 原点（或存在横向漂移）；通过同时监听 `NSClipView` 的
/// `boundsDidChangeNotification` 与 `frameDidChangeNotification`，
/// 滚动、`scrollTo`、窗口缩放与侧栏切换都能立即获知精确 `bounds`。
struct ScrollOffsetObserver: NSViewRepresentable {
    let onChange: ((CGPoint) -> Void)?
    let onRectChange: ((CGRect) -> Void)?

    init(onChange: @escaping (CGPoint) -> Void) {
        self.onChange = onChange
        self.onRectChange = nil
    }

    init(onRectChange: @escaping (CGRect) -> Void) {
        self.onChange = nil
        self.onRectChange = onRectChange
    }

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        view.onRectChange = onRectChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
        nsView.onRectChange = onRectChange
    }

    final class ObserverView: NSView {
        var onChange: ((CGPoint) -> Void)?
        var onRectChange: ((CGRect) -> Void)?

        private weak var observedScrollView: NSScrollView?
        private var isAttached = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            attach()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            attach()
        }

        private func attach() {
            guard let scrollView = enclosingScrollView else { return }
            if isAttached, observedScrollView === scrollView { return }
            if isAttached {
                NotificationCenter.default.removeObserver(self)
                observedScrollView?.contentView.postsBoundsChangedNotifications = false
                observedScrollView?.contentView.postsFrameChangedNotifications = false
            }
            isAttached = true
            observedScrollView = scrollView
            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            clipView.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipViewDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: clipView
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(clipViewDidChange(_:)),
                name: NSView.frameDidChangeNotification,
                object: clipView
            )
            emit(bounds: clipView.bounds)
        }

        @objc private func clipViewDidChange(_ notification: Notification) {
            guard let scrollView = observedScrollView ?? enclosingScrollView else { return }
            emit(bounds: scrollView.contentView.bounds)
        }

        private func emit(bounds: CGRect) {
            onChange?(bounds.origin)
            onRectChange?(bounds)
        }

        deinit {
            observedScrollView?.contentView.postsBoundsChangedNotifications = false
            observedScrollView?.contentView.postsFrameChangedNotifications = false
            NotificationCenter.default.removeObserver(self)
        }
    }
}
