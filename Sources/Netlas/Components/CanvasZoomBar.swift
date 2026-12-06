import SwiftUI

/// 画布右下角的统一缩放条：缩放比例、缩小/放大、适应窗口，可选“居中焦点”。
/// 形态与 LegendView 一致（Liquid Glass 胶囊 + 柔和投影），悬浮在画布之上。
struct CanvasZoomBar: View {
    let zoomPercent: Int
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void
    let onFit: () -> Void
    var onCenterFocus: (() -> Void)? = nil

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                iconButton(
                    systemImage: "minus",
                    help: "缩小",
                    action: onZoomOut
                )

                Text("\(zoomPercent)%")
                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40)

                iconButton(
                    systemImage: "plus",
                    help: "放大",
                    action: onZoomIn
                )

                Divider()
                    .frame(height: 14)

                iconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    help: "适应窗口",
                    action: onFit
                )

                if let onCenterFocus {
                    iconButton(
                        systemImage: "scope",
                        help: "居中焦点",
                        action: onCenterFocus
                    )
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .glassEffect(.regular, in: .capsule)
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .fixedSize()
        }
    }

    private func iconButton(
        systemImage: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 24, height: 24)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}
