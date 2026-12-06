import SwiftUI

/// 状态徽章：图标 + 文字标签（状态不只靠颜色，色盲也能分辨）。
struct StatusBadge: View {
    let status: NodeStatus

    var body: some View {
        Label {
            Text(status.label)
        } icon: {
            Image(systemName: status.systemImage)
        }
        .foregroundStyle(status.color)
    }
}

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

/// 图例（常驻）：6 种节点状态 + 法定死线/里程碑标记 + 语义关联线型。
/// 形态：Liquid Glass 漂浮条（`GlassEffectContainer` + `.glassEffect`），悬浮在画布之上；
/// 使用 `ViewThatFits` 在宽/中/窄窗口下自动切换为单行/双行/三行，禁止文字竖排挤压。
struct LegendView: View {
    var body: some View {
        GlassEffectContainer(spacing: 8) {
            legendBar
        }
    }

    private var legendBar: some View {
        ViewThatFits(in: .horizontal) {
            // 宽窗口：单行展示全部
            HStack(spacing: 12) {
                statusDots
                Divider().frame(height: 13)
                legalMarkers
                Divider().frame(height: 13)
                lineSamples
            }
            // 中等窗口：状态 + 标记一行，线型一行
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    statusDots
                    Divider().frame(height: 13)
                    legalMarkers
                }
                lineSamples
            }
            // 极窄窗口：三行紧凑排列
            VStack(alignment: .leading, spacing: 5) {
                statusDots
                legalMarkers
                lineSamples
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
    }

    private var statusDots: some View {
        HStack(spacing: 10) {
            ForEach(NodeStatus.allCases) { status in
                HStack(spacing: 4) {
                    Circle()
                        .fill(status.dotColor)
                        .frame(width: 7, height: 7)
                    Text(status.label)
                        .foregroundStyle(.primary.opacity(0.85))
                }
                .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var legalMarkers: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.orange)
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
