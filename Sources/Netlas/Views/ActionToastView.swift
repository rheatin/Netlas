import SwiftUI

/// 右下角紧凑操作反馈胶囊（Liquid Glass）：语义图标 + 单行信息 + 内联撤销胶囊 + 关闭按钮。
struct ActionToastView: View {
    let feedback: TransientFeedback
    let onUndo: () -> Void
    let onAction: () -> Void
    let onDismiss: () -> Void

    var body: some View {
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
                .fixedSize()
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
                .fixedSize()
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
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.16), radius: 10, y: 4)
        .frame(maxWidth: 420, alignment: .trailing)
    }
}
