import AppKit
import SwiftUI

/// 从 SwiftUI ScrollView 背后的 NSScrollView 读取真实滚动偏移。
///
/// macOS 26 的 `ScrollGeometry.visibleRect` 在两轴 ScrollView 中不一定等于
/// clip view 的 bounds 原点；粘性行头列需要精确偏移才能抵消横向滚动。
struct ScrollOffsetObserver: NSViewRepresentable {
    let onChange: (CGPoint) -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {
        nsView.onChange = onChange
    }

    final class ObserverView: NSView {
        var onChange: ((CGPoint) -> Void)?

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
            guard !isAttached, let scrollView = enclosingScrollView else { return }
            isAttached = true
            observedScrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(boundsDidChange(_:)),
                name: NSView.boundsDidChangeNotification,
                object: scrollView.contentView
            )
            onChange?(scrollView.contentView.bounds.origin)
        }

        @objc private func boundsDidChange(_ notification: Notification) {
            guard let scrollView = observedScrollView ?? enclosingScrollView else { return }
            onChange?(scrollView.contentView.bounds.origin)
        }

        deinit {
            observedScrollView?.contentView.postsBoundsChangedNotifications = false
            NotificationCenter.default.removeObserver(self)
        }
    }
}
