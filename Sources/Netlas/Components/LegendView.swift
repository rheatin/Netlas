import SwiftUI

/// 菱形（里程碑符号）。
struct DiamondShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
        path.closeSubpath()
        return path
    }
}

/// 图例（可一键收起/展开）：6 种节点状态 + 法定死线/里程碑标记 + 语义关联线型。
/// 形态：Liquid Glass 漂浮条（`GlassEffectContainer` + `.glassEffect`），悬浮在画布之上；
/// 使用 `ViewThatFits` 在宽/中/窄窗口下自动切换布局，并支持收起为紧凑「图例」胶囊，永不撞上缩放条。
struct LegendView: View {
    @AppStorage("netlas.legendCollapsed") private var isCollapsed = false
    @State private var isToggleHovered = false
    @State private var showNarrowPopover = false

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            if isCollapsed {
                collapsedPill
            } else {
                legendBar
            }
        }
    }

    private var collapsedPill: some View {
        Button {
            withAnimation(NetlasTheme.Motion.snap) {
                isCollapsed = false
            }
        } label: {
            HStack(spacing: NetlasTheme.Space.s4) {
                Image(systemName: "info.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isToggleHovered ? NetlasTheme.Text.primary : NetlasTheme.Text.secondary)
                Text("图例")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(NetlasTheme.Text.primary.opacity(0.86))
            }
            .padding(.horizontal, NetlasTheme.Space.s12)
            .padding(.vertical, NetlasTheme.Space.s6)
            .glassEffect(.regular.interactive(), in: .capsule)
            .overlay {
                Capsule().strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
        .onHover { isToggleHovered = $0 }
        .help("展开图例")
    }

    private var legendBar: some View {
        ViewThatFits(in: .horizontal) {
            // 宽窗口：单行展示全部 + 收起按钮
            HStack(spacing: NetlasTheme.Space.s12) {
                statusDots
                Divider().frame(height: 13)
                legalMarkers
                Divider().frame(height: 13)
                lineSamples
                collapseButton
            }
            // 中等窗口：状态 + 标记一行，线型一行
            HStack(alignment: .top, spacing: NetlasTheme.Space.s8) {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s6) {
                    HStack(spacing: NetlasTheme.Space.s12) {
                        statusDots
                        Divider().frame(height: 13)
                        legalMarkers
                    }
                    lineSamples
                }
                collapseButton
            }
            // 窄窗口：三行紧凑排列
            HStack(alignment: .top, spacing: NetlasTheme.Space.s8) {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s4) {
                    statusDots
                    legalMarkers
                    lineSamples
                }
                collapseButton
            }
            // 极窄窗口兜底：点击弹出紧凑图例气泡，绝不撞上右下角缩放条
            Button {
                showNarrowPopover.toggle()
            } label: {
                HStack(spacing: NetlasTheme.Space.s4) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 11, weight: .semibold))
                    Text("图例")
                        .font(NetlasTheme.TypeScale.caption)
                }
                .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .buttonStyle(NetlasInteractiveButtonStyle(
                role: .subtle,
                shape: .capsule,
                horizontalPadding: NetlasTheme.Space.s8,
                verticalPadding: NetlasTheme.Space.s4
            ))
            .help("查看图例")
            .popover(isPresented: $showNarrowPopover, arrowEdge: .top) {
                VStack(alignment: .leading, spacing: NetlasTheme.Space.s8) {
                    statusDots
                    Divider()
                    legalMarkers
                    Divider()
                    lineSamples
                }
                .font(NetlasTheme.TypeScale.captionRegular)
                .foregroundStyle(NetlasTheme.Text.secondary)
                .padding(NetlasTheme.Space.s12)
            }
        }
        .font(NetlasTheme.TypeScale.captionRegular)
        .foregroundStyle(NetlasTheme.Text.secondary)
        .padding(.horizontal, NetlasTheme.Space.s12)
        .padding(.vertical, NetlasTheme.Space.s8)
        .glassEffect(.regular, in: .rect(cornerRadius: NetlasTheme.Radius.xl))
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.xl, style: .continuous)
                .strokeBorder(NetlasTheme.Stroke.subtle, lineWidth: 0.75)
        }
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private var collapseButton: some View {
        Button {
            withAnimation(NetlasTheme.Motion.snap) {
                isCollapsed = true
            }
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(isToggleHovered ? NetlasTheme.Text.primary : NetlasTheme.Text.secondary)
                .frame(width: 20, height: 20)
                .background(
                    Circle().fill(isToggleHovered ? NetlasTheme.Control.hover : NetlasTheme.Control.fill)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isToggleHovered = $0 }
        .help("收起图例")
    }

    private var statusDots: some View {
        HStack(spacing: 10) {
            ForEach(NodeStatus.allCases) { status in
                HStack(spacing: 4) {
                    Circle()
                        .fill(status.dotColor)
                        .frame(width: 7, height: 7)
                    Text(status.label)
                        .foregroundStyle(NetlasTheme.Text.primary.opacity(0.85))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var legalMarkers: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Semantic.warning.foreground)
                Text("法定死线")
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                DiamondShape()
                    .fill(Color.accentColor)
                    .frame(width: 9, height: 9)
                Text("里程碑")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var lineSamples: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                HStack(spacing: 2) {
                    LineSample(dash: [], lineWidth: 2, roundCap: false, width: 12)
                        .foregroundStyle(.primary)
                    LineSample(dash: [3, 2], lineWidth: 2, roundCap: false, width: 12)
                        .foregroundStyle(.primary.opacity(0.75))
                }
                Text("先决依赖")
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                LineSample(dash: [5, 2.5, 1.5, 2.5], lineWidth: 2, roundCap: false, width: 22)
                    .foregroundStyle(.teal)
                Text("共用证据")
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                LineSample(dash: [3.5, 2.5], lineWidth: 2.2, roundCap: false, width: 20)
                    .foregroundStyle(.red)
                Text("排期冲突")
            }
            .fixedSize(horizontal: true, vertical: false)

            HStack(spacing: 4) {
                LineSample(dash: [0.1, 4], lineWidth: 2.4, roundCap: true, width: 20)
                    .foregroundStyle(.secondary)
                Text("父子/分支")
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// 图例里的线样：支持实线 / 虚线 / 点划线 / 圆点线。
private struct LineSample: View {
    let dash: [CGFloat]
    let lineWidth: CGFloat
    let roundCap: Bool
    var width: CGFloat = 22

    var body: some View {
        Line()
            .stroke(style: StrokeStyle(lineWidth: lineWidth, lineCap: roundCap ? .round : .butt, dash: dash))
            .frame(width: width, height: 3)
    }
}

private struct Line: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}
