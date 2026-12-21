import SwiftUI

/// 画布右下角的统一缩放条：缩放比例（点击重置 100%）、缩小/放大、适应窗口，可选“居中焦点”。
/// 形态与 LegendView 一致（Liquid Glass 胶囊 + 柔和投影），悬浮在画布之上。
struct CanvasZoomBar: View {
    let zoomPercent: Int
    let onZoomOut: () -> Void
    let onZoomIn: () -> Void
    let onFit: () -> Void
    var onResetZoom: (() -> Void)? = nil
    var onCenterFocus: (() -> Void)? = nil
    var canZoomOut: Bool = true
    var canZoomIn: Bool = true

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 2) {
                ZoomBarIconButton(
                    systemImage: "minus",
                    help: "缩小（⌘-）",
                    isDisabled: !canZoomOut,
                    action: onZoomOut
                )

                ZoomBarPercentButton(
                    zoomPercent: zoomPercent,
                    action: onResetZoom
                )

                ZoomBarIconButton(
                    systemImage: "plus",
                    help: "放大（⌘=）",
                    isDisabled: !canZoomIn,
                    action: onZoomIn
                )

                Rectangle()
                    .fill(NetlasTheme.Stroke.standard)
                    .frame(width: 1, height: 14)

                ZoomBarIconButton(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    help: "适应窗口（⇧⌘0）",
                    isDisabled: false,
                    action: onFit
                )

                if let onCenterFocus {
                    ZoomBarIconButton(
                        systemImage: "scope",
                        help: "居中焦点（⌘J）",
                        isDisabled: false,
                        action: onCenterFocus
                    )
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s6)
            .padding(.vertical, NetlasTheme.Space.s4)
            .glassEffect(.regular, in: .capsule)
            .overlay {
                Capsule()
                    .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
            .fixedSize()
        }
    }
}

private struct ZoomBarIconButton: View {
    let systemImage: String
    let help: String
    let isDisabled: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            action()
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(
                    NetlasTheme.Text.primary.opacity(isDisabled ? 0.28 : (isHovered ? 0.96 : 0.80))
                )
                .frame(width: 24, height: 24)
                .background(
                    Circle().fill(isHovered && !isDisabled ? NetlasTheme.Control.hover : .clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
        .help(help)
    }
}

private struct ZoomBarPercentButton: View {
    let zoomPercent: Int
    let action: (() -> Void)?

    @State private var isHovered = false

    var body: some View {
        Button {
            action?()
        } label: {
            Text("\(zoomPercent)%")
                .font(NetlasTheme.TypeScale.caption)
                .netlasNumeric()
                .foregroundStyle(
                    NetlasTheme.Text.primary.opacity(isHovered && action != nil ? 0.96 : 0.82)
                )
                .frame(width: 44, height: 22)
                .background(
                    Capsule().fill(isHovered && action != nil ? NetlasTheme.Control.hover : .clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .onHover { isHovered = $0 }
        .help(action != nil ? "点击重置 100%（⌘0）" : "当前缩放比例")
    }
}
