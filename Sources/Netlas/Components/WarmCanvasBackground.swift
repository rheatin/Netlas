import SwiftUI

/// 画布底：克制的暖灰微渐变（中性暖调，明确不用蓝紫「AI 渐变」）。
/// 作用有二：给 Liquid Glass 卡片提供可折射/模糊的背景层次（kit 规则：
/// 玻璃贴在死平底色上只会读成灰丸子）；让网格线、泳道带与玻璃面之间有纵深。
/// 网络图、甘特、Inspector 共用，保证三栏是同一个视觉世界。
struct WarmCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        LinearGradient(
            colors: colorScheme == .dark
                ? [Color(red: 0.163, green: 0.155, blue: 0.147),
                   Color(red: 0.106, green: 0.102, blue: 0.096)]
                : [Color(red: 0.961, green: 0.949, blue: 0.929),
                   Color(red: 0.906, green: 0.886, blue: 0.847)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing)
    }
}
