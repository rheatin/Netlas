import SwiftUI

/// 底部浮动更新提示：自动检查发现新版本时滑入，不打断当前操作。
struct UpdateToast: View {
    let info: ReleaseInfo
    let onUpdate: () -> Void
    let onLater: () -> Void

    var body: some View {
        HStack(spacing: NetlasTheme.Space.s12) {
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.16))
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            .frame(width: 36, height: 36)

            VStack(alignment: .leading, spacing: NetlasTheme.Space.s2) {
                Text("Netlas \(info.version) 已发布")
                    .font(NetlasTheme.TypeScale.bodySemibold)
                    .foregroundStyle(NetlasTheme.Text.primary)
                Text("现在可以下载更新；当前工作区不会被修改。")
                    .font(NetlasTheme.TypeScale.captionRegular)
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }

            Spacer(minLength: NetlasTheme.Space.s8)

            Button("查看更新", action: onUpdate)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

            Button("稍后", action: onLater)
                .controlSize(.small)
        }
        .padding(.horizontal, NetlasTheme.Space.s16)
        .padding(.vertical, NetlasTheme.Space.s12)
        .frame(maxWidth: 560)
        .background(
            .regularMaterial,
            in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.accent(Color.accentColor), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.16), radius: 14, y: 5)
    }
}
