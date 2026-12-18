import SwiftUI

/// 右下角紧凑操作反馈卡片（Rex 风格）：语义图标 + 单行信息 + 内联撤销胶囊 + 关闭按钮。
struct ActionToastView: View {
    let feedback: TransientFeedback
    let onUndo: () -> Void
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
        HStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: feedback.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(feedback.tint)
                .frame(width: 16)

            Text(feedback.message)
                .font(NetlasTheme.TypeScale.bodySmallMedium)
                .foregroundStyle(NetlasTheme.Text.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            if feedback.action == .openChangelog {
                Button(action: onAction) {
                    Text("查看更新内容")
                        .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: 3
                ))
                .help("打开版本更新内容")
            } else if feedback.canUndo || feedback.action == .undo {
                Button(action: onUndo) {
                    HStack(spacing: NetlasTheme.Space.s2) {
                        Image(systemName: "arrow.uturn.backward")
                            .font(.system(size: 9, weight: .semibold))
                        Text("撤销 ⌘Z")
                            .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                    }
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: 3
                ))
                .help("撤销上一步（⌘Z）")
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .frame(width: 14, height: 14)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .ghost,
                shape: .circle,
                horizontalPadding: 4,
                verticalPadding: 4
            ))
            .help("关闭提示")
        }
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, 9)
        .background(NetlasTheme.Surface.surfaceRaised.opacity(0.84), in: shape)
        .background(.regularMaterial, in: shape)
        .overlay {
            shape.strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }
}
