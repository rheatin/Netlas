import SwiftUI

/// 画布底：克制的暖灰微渐变（中性暖调，明确不用蓝紫「AI 渐变」）。
/// 作用有二：给 Liquid Glass 卡片提供可折射/模糊的背景层次（kit 规则：
/// 玻璃贴在死平底色上只会读成灰丸子）；让网格线、泳道带与玻璃面之间有纵深。
/// 网络图、甘特、Inspector 共用，保证三栏是同一个视觉世界。
/// 颜色由 `NetlasTheme.Surface` 统一提供，随明暗外观自适应。
struct WarmCanvasBackground: View {
    var body: some View {
        LinearGradient(
            colors: [NetlasTheme.Surface.canvasTop, NetlasTheme.Surface.canvasBottom],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }
}
