import SwiftUI

/// 右下角紧凑更新提示（Liquid Glass）：与 ActionToastView 共用同一 Toast 栈与视觉语法。
struct UpdateToast: View {
    let info: ReleaseInfo
    let onUpdate: () -> Void
    let onLater: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        HStack(spacing: NetlasTheme.Space.s8) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text("Netlas \(info.version) 可更新")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                    .lineLimit(1)
                Text("不改当前数据，随时可安装")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
                    .lineLimit(1)
            }

            Button("查看更新", action: onUpdate)
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .accent,
                    shape: .capsule,
                    horizontalPadding: NetlasTheme.Space.s8,
                    verticalPadding: 4
                ))
                .font(NetlasTheme.TypeScale.caption.weight(.semibold))
                .fixedSize()

            Button(action: onLater) {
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
            .help("稍后提醒")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .overlay {
            shape.strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
        .frame(maxWidth: 390, alignment: .trailing)
    }
}
