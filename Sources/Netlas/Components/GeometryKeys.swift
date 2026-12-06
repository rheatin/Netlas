import SwiftUI

/// 滚动偏移（macOS 14 兼容：onScrollGeometryChange 需 macOS 15+）。
/// 用法：内容视图 .background(GeometryReader { proxy in Color.clear.preference(key: ScrollOffsetKey.self, value: proxy.frame(in: .named("…")).origin) })，
/// 外层 ScrollView .coordinateSpace(name: "…")，再 .onPreferenceChange(ScrollOffsetKey.self) 取 -origin。
struct ScrollOffsetKey: PreferenceKey {
    static var defaultValue: CGPoint = .zero
    static func reduce(value: inout CGPoint, nextValue: () -> CGPoint) {
        value = nextValue()
    }
}

/// 窗口内容尺寸（macOS 14 兼容：onGeometryChange 需 macOS 15+）。
struct WindowSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        value = nextValue()
    }
}
