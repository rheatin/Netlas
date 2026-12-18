import SwiftUI

/// 右下角紧凑更新提示（Rex 风格）：与 ActionToastView 共用同一 Toast 栈与视觉语法。
struct UpdateToast: View {
    let info: ReleaseInfo
    let onUpdate: () -> Void
    let onLater: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: NetlasTheme.Radius.lg, style: .continuous)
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

            Spacer(minLength: 0)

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
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, 9)
        .frame(maxWidth: 390)
        .background(NetlasTheme.Surface.surfaceRaised.opacity(0.84), in: shape)
        .background(.regularMaterial, in: shape)
        .overlay {
            shape.strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 4)
    }
}
