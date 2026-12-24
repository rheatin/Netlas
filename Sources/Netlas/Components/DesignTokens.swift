import AppKit
import SwiftUI

/// Netlas 语义设计令牌：暖调编辑向 macOS 风格（Light / Dark 自适应）。
///
/// 颜色统一用 `NSColor(name:dynamicProvider:)` 解析，因此在 SwiftUI `Color`、`Canvas`
/// 与 AppKit 图层里都能拿到随外观切换的同一个值，不需要逐处传 `ColorScheme`。
enum NetlasTheme {}

// MARK: - Dynamic Color Helper

private func netlasRGB(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
}

extension Color {
    /// 由明暗两套 `NSColor` 生成的动态颜色，随系统外观自动切换。
    static func netlasAdaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Tone

/// 语义状态的四件套（前景 / 底色 / 描边 / 实底），取代散落的 `.opacity(0.12)` / `.opacity(0.28)`。
struct NetlasTone: Equatable, Sendable {
    let foreground: Color
    let background: Color
    let border: Color
    let solidBackground: Color

    init(
        foreground: Color,
        background: Color,
        border: Color,
        solidBackground: Color? = nil
    ) {
        self.foreground = foreground
        self.background = background
        self.border = border
        self.solidBackground = solidBackground ?? foreground
    }

    static func adaptive(
        light: (r: Double, g: Double, b: Double),
        dark: (r: Double, g: Double, b: Double),
        solidLight: (r: Double, g: Double, b: Double)? = nil,
        solidDark: (r: Double, g: Double, b: Double)? = nil
    ) -> NetlasTone {
        let sLight = solidLight ?? light
        let sDark = solidDark ?? dark
        return NetlasTone(
            foreground: .netlasAdaptive(
                light: netlasRGB(light.r, light.g, light.b),
                dark: netlasRGB(dark.r, dark.g, dark.b)
            ),
            background: .netlasAdaptive(
                light: netlasRGB(light.r, light.g, light.b, 0.11),
                dark: netlasRGB(dark.r, dark.g, dark.b, 0.16)
            ),
            border: .netlasAdaptive(
                light: netlasRGB(light.r, light.g, light.b, 0.30),
                dark: netlasRGB(dark.r, dark.g, dark.b, 0.36)
            ),
            solidBackground: .netlasAdaptive(
                light: netlasRGB(sLight.r, sLight.g, sLight.b),
                dark: netlasRGB(sDark.r, sDark.g, sDark.b)
            )
        )
    }
}

// MARK: - Surface

extension NetlasTheme {
    /// 背景、卡片与栏位填充：暖调中性，替代冷灰 `controlBackgroundColor` 与随手写的 `Color.primary.opacity(x)`。
    enum Surface {
        static let canvasTop: Color = .netlasAdaptive(
            light: netlasRGB(0.945, 0.931, 0.906),
            dark: netlasRGB(0.118, 0.112, 0.106)
        )
        static let canvasBottom: Color = .netlasAdaptive(
            light: netlasRGB(0.896, 0.875, 0.835),
            dark: netlasRGB(0.086, 0.082, 0.078)
        )
        /// 安静的下沉区域：分组次面、内嵌槽位、表格区块。
        static let surfaceSubtle: Color = .netlasAdaptive(
            light: netlasRGB(0.941, 0.930, 0.910),
            dark: netlasRGB(0.142, 0.134, 0.125)
        )
        /// 主卡片 / 区块 / 表头填充（浅色象牙白、深色暖炭）。
        static let surface: Color = .netlasAdaptive(
            light: netlasRGB(0.990, 0.985, 0.974),
            dark: netlasRGB(0.172, 0.162, 0.149)
        )
        /// 抬升面：浮层 / 弹出面板 / 悬停卡片。
        static let surfaceRaised: Color = .netlasAdaptive(
            light: netlasRGB(1.000, 0.996, 0.988),
            dark: netlasRGB(0.212, 0.199, 0.183)
        )
        /// 可编辑输入控件底色：浅色近白抬升（明确「可输入」），深色微凹以与卡片区分。
        static let input: Color = .netlasAdaptive(
            light: netlasRGB(0.998, 0.996, 0.992),
            dark: netlasRGB(0.118, 0.114, 0.109)
        )
        /// 表头与时间轴刻度带：与 canvas 同温，不突兀。
        static let headerBar: Color = .netlasAdaptive(
            light: netlasRGB(0.955, 0.944, 0.924),
            dark: netlasRGB(0.138, 0.130, 0.120)
        )
    }
}

// MARK: - Stroke

extension NetlasTheme {
    enum Stroke {
        /// 结构细线 / 分隔线（克制的不透明度）。
        static let subtle: Color = .netlasAdaptive(
            light: netlasRGB(0, 0, 0, 0.11),
            dark: netlasRGB(1, 1, 1, 0.14)
        )
        /// 清晰的交互控件 / 卡片描边。
        static let standard: Color = .netlasAdaptive(
            light: netlasRGB(0, 0, 0, 0.19),
            dark: netlasRGB(1, 1, 1, 0.24)
        )
        /// 克制的强调色描边。
        static func accent(_ color: Color) -> Color {
            color.opacity(0.40)
        }
    }
}

// MARK: - Control

extension NetlasTheme {
    enum Control {
        static let fill: Color = .netlasAdaptive(
            light: netlasRGB(0, 0, 0, 0.055),
            dark: netlasRGB(1, 1, 1, 0.085)
        )
        static let hover: Color = .netlasAdaptive(
            light: netlasRGB(0, 0, 0, 0.10),
            dark: netlasRGB(1, 1, 1, 0.14)
        )
        static let pressed: Color = .netlasAdaptive(
            light: netlasRGB(0, 0, 0, 0.16),
            dark: netlasRGB(1, 1, 1, 0.20)
        )
        static let focusRing: Color = Color.accentColor.opacity(0.45)
    }
}

// MARK: - Text

extension NetlasTheme {
    enum Text {
        static let primary: Color = .netlasAdaptive(
            light: netlasRGB(0.14, 0.13, 0.12),
            dark: netlasRGB(0.95, 0.93, 0.90)
        )
        static let secondary: Color = .netlasAdaptive(
            light: netlasRGB(0.40, 0.38, 0.36),
            dark: netlasRGB(0.72, 0.69, 0.65)
        )
        static let tertiary: Color = .netlasAdaptive(
            light: netlasRGB(0.46, 0.44, 0.41),
            dark: netlasRGB(0.62, 0.59, 0.55)
        )
    }
}

// MARK: - Semantic

extension NetlasTheme {
    enum Semantic {
        /// 参考类语义色的唯一出处：统一浅/深色下的靛蓝，不再各处写死 RGB。
        static let reference: Color = .netlasAdaptive(
            light: netlasRGB(0.34, 0.36, 0.78),
            dark: netlasRGB(0.62, 0.64, 1.0)
        )

        static let overdue: NetlasTone = .adaptive(
            light: (0.74, 0.13, 0.11),
            dark: (1.00, 0.52, 0.48),
            solidLight: (0.76, 0.14, 0.12),
            solidDark: (0.78, 0.20, 0.18)
        )
        static let warning: NetlasTone = .adaptive(
            light: (0.60, 0.33, 0.02),
            dark: (1.00, 0.68, 0.30),
            solidLight: (0.66, 0.36, 0.02),
            solidDark: (0.68, 0.39, 0.06)
        )
        static let success: NetlasTone = .adaptive(
            light: (0.08, 0.45, 0.28),
            dark: (0.38, 0.84, 0.62),
            solidLight: (0.10, 0.48, 0.30),
            solidDark: (0.14, 0.52, 0.34)
        )
        static let info: NetlasTone = .adaptive(
            light: (0.12, 0.36, 0.70),
            dark: (0.48, 0.70, 1.00),
            solidLight: (0.14, 0.39, 0.74),
            solidDark: (0.20, 0.46, 0.80)
        )
        static let neutral: NetlasTone = .adaptive(
            light: (0.38, 0.36, 0.34),
            dark: (0.74, 0.71, 0.67),
            solidLight: (0.40, 0.38, 0.36),
            solidDark: (0.42, 0.40, 0.38)
        )
        /// 归档标记的暖棕色：浅色深棕、深色暖橙，避免在 UI 层再写死 RGB。
        static let archived: Color = .netlasAdaptive(
            light: netlasRGB(0.62, 0.40, 0.12),
            dark: netlasRGB(1.0, 0.62, 0.30)
        )

        /// 任意项目色 / 状态色 → 语义四件套。
        static func tone(for color: Color, colorScheme: ColorScheme) -> NetlasTone {
            let isDark = colorScheme == .dark
            return NetlasTone(
                foreground: color,
                background: color.opacity(isDark ? 0.16 : 0.11),
                border: color.opacity(isDark ? 0.36 : 0.30)
            )
        }
    }
}

// MARK: - Type Scale

extension NetlasTheme {
    /// 严格整数磅字号体系（禁止 `.5pt` 字号散落）。
    enum TypeScale {
        static let caption: Font = .system(size: 11, weight: .medium)
        static let captionRegular: Font = .system(size: 11, weight: .regular)
        /// 画布极紧凑徽标 / 时间戳（10pt，严格整数）。
        static let captionCompact: Font = .system(size: 10, weight: .medium)
        static let captionCompactRegular: Font = .system(size: 10, weight: .regular)
        static let bodySmall: Font = .system(size: 12, weight: .regular)
        static let bodySmallMedium: Font = .system(size: 12, weight: .medium)
        static let bodySmallSemibold: Font = .system(size: 12, weight: .semibold)
        static let body: Font = .system(size: 13, weight: .regular)
        static let bodyMedium: Font = .system(size: 13, weight: .medium)
        static let bodySemibold: Font = .system(size: 13, weight: .semibold)
        static let section: Font = .system(size: 15, weight: .semibold)
        static let title: Font = .system(size: 17, weight: .semibold)
        static let display: Font = .system(size: 22, weight: .semibold)
        static let monoCaption: Font = .system(size: 11, weight: .medium, design: .monospaced)
    }

    /// 4pt / 8pt 网格间距。
    enum Space {
        static let s2: CGFloat = 2
        static let s4: CGFloat = 4
        static let s6: CGFloat = 6
        static let s8: CGFloat = 8
        static let s12: CGFloat = 12
        static let s16: CGFloat = 16
        static let s20: CGFloat = 20
        static let s24: CGFloat = 24
    }

    enum Radius {
        static let sm: CGFloat = 6
        static let md: CGFloat = 8
        static let lg: CGFloat = 12
        static let xl: CGFloat = 14
    }

    /// 共享布局度量：浮动 Liquid Glass 工具栏高度，用于各视图顶部安全避让。
    enum Layout {
        static let floatingToolbarHeight: CGFloat = 52
    }

    enum Motion {
        static let hover: Animation = .easeOut(duration: 0.14)
        static let snap: Animation = .snappy(duration: 0.22)
        static let panel: Animation = .spring(response: 0.28, dampingFraction: 0.88)
    }
}

// MARK: - Shared Primitives

extension View {
    /// 计数器 / 日期统一等宽数字。
    func netlasNumeric() -> some View {
        monospacedDigit()
    }
}

enum NetlasPillStyle {
    case subtle
    case tinted(Color)
    case tone(NetlasTone)
    case solid(Color)
    case solidTone(NetlasTone)
}

extension NodeStatus {
    var netlasTone: NetlasTone {
        switch self {
        case .notStarted: return NetlasTheme.Semantic.neutral
        case .inProgress: return NetlasTheme.Semantic.info
        case .waiting: return NetlasTheme.Semantic.warning
        case .done: return NetlasTheme.Semantic.success
        case .blocked: return NetlasTheme.Semantic.overdue
        case .skipped:
            return NetlasTone(
                foreground: NetlasTheme.Text.tertiary,
                background: NetlasTheme.Control.fill,
                border: NetlasTheme.Stroke.subtle,
                solidBackground: NetlasTheme.Semantic.neutral.solidBackground
            )
        }
    }
}

extension PartyRole {
    /// 按诉讼身份（而非案件色）统一着色，明暗模式均满足高对比度：
    /// - 原告 / 申请人 / 上诉人（主张权利方）：湛蓝 info
    /// - 申请执行人（执行追偿方）：翠绿 success
    /// - 被告 / 被申请人 / 被上诉人 / 被执行人（被主张/应诉方）：绯红 overdue
    /// - 第三人（中立/第三方）：琥珀 warning
    var netlasTone: NetlasTone {
        switch self {
        case .plaintiff, .applicant, .appellant:
            return NetlasTheme.Semantic.info
        case .enforcementApplicant:
            return NetlasTheme.Semantic.success
        case .defendant, .respondent, .appellee, .enforcementDebtor:
            return NetlasTheme.Semantic.overdue
        case .thirdParty:
            return NetlasTheme.Semantic.warning
        }
    }
}

enum NetlasPillSize {
    case compact
    case regular
}

/// 统一胶囊徽标：状态标签、计数、分类标记共用一套几何与配色。
struct NetlasPill: View {
    let text: String
    var style: NetlasPillStyle = .subtle
    var size: NetlasPillSize = .compact
    var systemImage: String? = nil
    var numeric: Bool = false
    /// 允许在窄行内收缩截断（默认保持固有宽度）。
    var shrinkable: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }

    private var foreground: Color {
        switch style {
        case .subtle: return NetlasTheme.Text.secondary
        case .tinted(let color): return color
        case .tone(let tone): return tone.foreground
        case .solid, .solidTone: return .white
        }
    }

    private var background: Color {
        switch style {
        case .subtle: return NetlasTheme.Control.fill
        case .tinted(let color): return color.opacity(isDark ? 0.16 : 0.11)
        case .tone(let tone): return tone.background
        case .solid(let color): return color
        case .solidTone(let tone): return tone.solidBackground
        }
    }

    private var border: Color {
        switch style {
        case .subtle: return NetlasTheme.Stroke.subtle
        case .tinted(let color): return color.opacity(isDark ? 0.36 : 0.30)
        case .tone(let tone): return tone.border
        case .solid, .solidTone: return .clear
        }
    }

    var body: some View {
        let hPad: CGFloat = size == .compact ? 4 : NetlasTheme.Space.s8
        let vPad: CGFloat = size == .compact ? NetlasTheme.Space.s2 : NetlasTheme.Space.s4
        HStack(spacing: NetlasTheme.Space.s4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: size == .compact ? 9 : 10, weight: .semibold))
            }
            Text(text)
                .font(size == .compact ? NetlasTheme.TypeScale.captionCompact : NetlasTheme.TypeScale.caption)
                .lineLimit(1)
                .truncationMode(.tail)
                .modifier(NetlasNumericModifier(enabled: numeric))
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, hPad)
        .padding(.vertical, vPad)
        .background(background, in: Capsule())
        .overlay {
            Capsule().strokeBorder(border, lineWidth: 0.75)
        }
        .modifier(NetlasPillSizing(shrinkable: shrinkable))
    }
}

private struct NetlasPillSizing: ViewModifier {
    let shrinkable: Bool

    func body(content: Content) -> some View {
        if shrinkable {
            content
        } else {
            content.fixedSize(horizontal: true, vertical: false)
        }
    }
}

private struct NetlasNumericModifier: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.monospacedDigit()
        } else {
            content
        }
    }
}

/// 按钮语义角色：决定静止 / 悬停 / 按下三态的底色、描边与前景色。
enum NetlasButtonRole {
    /// 默认：图标 / 内联 / 关闭 / 菜单按钮。静止完全透明，仅悬停 / 按下出现中性底色。
    case ghost
    /// 独立次按钮：静止保留单层轻底（绝不放进已有胶囊容器内）。
    case subtle
    /// 主要建设性 CTA：清晰强调底色 + 强调前景。
    case accent
    /// 谨慎 / 解绑 / 半风险操作：暖琥珀底色 + 警示前景。
    case warning
    /// 显著破坏性 CTA：静止即柔红底 + 红描边 + 鲜明红字，悬停 / 按下加深。
    case destructive
    /// 行内破坏性图标按钮：静止透明（零方框！）但图标明确警示红，悬停 / 按下渐显圆形柔红底。
    case destructiveGhost
}

/// 按钮几何形状。
enum NetlasButtonShape {
    case roundedRect(CGFloat)
    case capsule
    case circle
}

/// 可交互按钮的通用样式：自带悬停 / 按下反馈与柔和过渡，替代无反馈的 `.buttonStyle(.plain)`。
struct NetlasInteractiveButtonStyle: ButtonStyle {
    var role: NetlasButtonRole = .ghost
    var shape: NetlasButtonShape = .roundedRect(NetlasTheme.Radius.md)
    var horizontalPadding: CGFloat
    var verticalPadding: CGFloat
    var fillsWidth: Bool = false

    init(
        role: NetlasButtonRole = .ghost,
        shape: NetlasButtonShape = .roundedRect(NetlasTheme.Radius.md),
        horizontalPadding: CGFloat? = nil,
        verticalPadding: CGFloat? = nil,
        fillsWidth: Bool = false
    ) {
        self.role = role
        self.shape = shape
        if case .circle = shape {
            let pad = horizontalPadding ?? verticalPadding ?? 0
            self.horizontalPadding = pad
            self.verticalPadding = verticalPadding ?? pad
        } else {
            self.horizontalPadding = horizontalPadding ?? NetlasTheme.Space.s8
            self.verticalPadding = verticalPadding ?? NetlasTheme.Space.s4
        }
        self.fillsWidth = fillsWidth
    }

    init(
        role: NetlasButtonRole = .ghost,
        cornerRadius: CGFloat,
        horizontalPadding: CGFloat = NetlasTheme.Space.s8,
        verticalPadding: CGFloat = NetlasTheme.Space.s4,
        fillsWidth: Bool = false
    ) {
        self.role = role
        self.shape = .roundedRect(cornerRadius)
        self.horizontalPadding = horizontalPadding
        self.verticalPadding = verticalPadding
        self.fillsWidth = fillsWidth
    }

    func makeBody(configuration: Configuration) -> some View {
        NetlasInteractiveButtonBody(
            configuration: configuration,
            role: role,
            shape: shape,
            horizontalPadding: horizontalPadding,
            verticalPadding: verticalPadding,
            fillsWidth: fillsWidth
        )
    }
}

private struct NetlasInteractiveButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let role: NetlasButtonRole
    let shape: NetlasButtonShape
    let horizontalPadding: CGFloat
    let verticalPadding: CGFloat
    let fillsWidth: Bool

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    private var isDark: Bool { colorScheme == .dark }
    private var isActive: Bool { isHovered || configuration.isPressed }

    private var resolvedShape: AnyShape {
        switch shape {
        case .roundedRect(let r):
            return AnyShape(RoundedRectangle(cornerRadius: r, style: .continuous))
        case .capsule:
            return AnyShape(Capsule())
        case .circle:
            return AnyShape(Circle())
        }
    }

    private var fill: Color {
        let pressed = configuration.isPressed
        switch role {
        case .ghost:
            if pressed { return NetlasTheme.Control.pressed }
            if isHovered { return NetlasTheme.Control.hover }
            return .clear
        case .subtle:
            if pressed { return NetlasTheme.Control.pressed }
            if isHovered { return NetlasTheme.Control.hover }
            return NetlasTheme.Control.fill
        case .accent:
            if pressed { return Color.accentColor.opacity(isDark ? 0.34 : 0.24) }
            if isHovered { return Color.accentColor.opacity(isDark ? 0.26 : 0.18) }
            return Color.accentColor.opacity(isDark ? 0.18 : 0.12)
        case .warning:
            if pressed { return NetlasTheme.Semantic.warning.foreground.opacity(isDark ? 0.30 : 0.20) }
            if isHovered { return NetlasTheme.Semantic.warning.foreground.opacity(isDark ? 0.22 : 0.14) }
            return NetlasTheme.Semantic.warning.background
        case .destructive:
            if pressed { return Color.red.opacity(isDark ? 0.36 : 0.24) }
            if isHovered { return Color.red.opacity(isDark ? 0.28 : 0.18) }
            return NetlasTheme.Semantic.overdue.background
        case .destructiveGhost:
            if pressed { return Color.red.opacity(isDark ? 0.30 : 0.20) }
            if isHovered { return NetlasTheme.Semantic.overdue.background }
            return .clear
        }
    }

    private var border: Color? {
        switch role {
        case .accent:
            if isActive { return Color.accentColor.opacity(isDark ? 0.55 : 0.42) }
            return Color.accentColor.opacity(isDark ? 0.36 : 0.24)
        case .warning:
            if isActive { return NetlasTheme.Semantic.warning.foreground.opacity(0.65) }
            return NetlasTheme.Semantic.warning.border
        case .destructive:
            if isActive { return NetlasTheme.Semantic.overdue.foreground.opacity(0.65) }
            return NetlasTheme.Semantic.overdue.border
        case .destructiveGhost:
            return isActive ? NetlasTheme.Semantic.overdue.border : nil
        case .subtle:
            return isActive ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle
        case .ghost:
            return nil
        }
    }

    private var foreground: Color? {
        switch role {
        case .ghost, .subtle:
            return nil
        case .accent:
            return Color.accentColor
        case .warning:
            return NetlasTheme.Semantic.warning.foreground
        case .destructive:
            return NetlasTheme.Semantic.overdue.foreground
        case .destructiveGhost:
            return isActive
                ? NetlasTheme.Semantic.overdue.foreground
                : NetlasTheme.Semantic.overdue.foreground.opacity(0.82)
        }
    }

    var body: some View {
        let resolvedShape = self.resolvedShape
        let content = configuration.label
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil)

        Group {
            if let foreground {
                content.foregroundStyle(foreground)
            } else {
                content
            }
        }
        .background(resolvedShape.fill(fill))
        .overlay {
            if let border {
                resolvedShape.stroke(border, lineWidth: 0.75)
            }
        }
        .contentShape(resolvedShape)
        .scaleEffect(configuration.isPressed ? 0.98 : 1)
        .animation(NetlasTheme.Motion.hover, value: isHovered)
        .animation(NetlasTheme.Motion.hover, value: configuration.isPressed)
        .onHover { isHovered = $0 }
    }
}


// MARK: - Case Monogram Badge

/// 紧凑的案件字母/首字徽标：项目色 + 首字 + 底部 2pt 进度细线 + 可选右上角状态圆点。
/// 用于侧栏案件行（20pt）与案件集叠层小徽标（18pt）。
struct NetlasCaseMonogramBadge: View {
    enum Size {
        case regular
        case mini
    }

    let name: String
    var color: Color
    var progressRatio: Double? = nil
    var statusDot: Color? = nil
    var size: Size = .regular

    @Environment(\.colorScheme) private var colorScheme

    private var isDark: Bool { colorScheme == .dark }
    private var dimension: CGFloat { size == .mini ? 18 : 20 }
    private var corner: CGFloat { size == .mini ? 5 : 6 }
    private var monogramFont: Font {
        size == .mini
            ? .system(size: 10, weight: .bold)
            : .system(size: 11, weight: .bold)
    }

    private var monogram: String {
        let skip = CharacterSet(charactersIn: "（(【[「『《〈 \t\n")
        for ch in name {
            guard String(ch).rangeOfCharacter(from: skip) == nil else { continue }
            if ch.isLetter || ch.isNumber {
                return String(ch).uppercased()
            }
        }
        return "案"
    }

    private var clampedRatio: Double {
        min(max(progressRatio ?? 0, 0), 1)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        ZStack(alignment: .bottom) {
            shape.fill(color.opacity(isDark ? 0.22 : 0.14))
            Text(monogram)
                .font(monogramFont)
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if clampedRatio > 0 {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Rectangle().fill(color.opacity(isDark ? 0.22 : 0.16))
                        Rectangle()
                            .fill(color)
                            .frame(width: max(1, proxy.size.width * CGFloat(clampedRatio)))
                    }
                }
                .frame(height: 2)
            }
        }
        .frame(width: dimension, height: dimension)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(color.opacity(isDark ? 0.42 : 0.30), lineWidth: 0.75)
        }
        .overlay(alignment: .topTrailing) {
            if let statusDot {
                Circle()
                    .fill(statusDot)
                    .frame(width: 5.5, height: 5.5)
                    .overlay {
                        Circle().strokeBorder(NetlasTheme.Surface.surface, lineWidth: 1.5)
                    }
                    .offset(x: 1.5, y: -1.5)
            }
        }
        .fixedSize()
    }
}

// MARK: - Floating Toolbar Scroll Feather

extension View {
    /// 滚动视图顶部的柔和渐隐遮罩：让滚动到浮动 Liquid Glass 工具栏下方的内容保持可读，
    /// 不产生硬边色块。不参与命中测试。
    func netlasTopToolbarFeather(height: CGFloat = 56) -> some View {
        overlay(alignment: .top) {
            LinearGradient(
                colors: [
                    NetlasTheme.Surface.canvasTop.opacity(0.88),
                    NetlasTheme.Surface.canvasTop.opacity(0.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Liquid Glass Modal Sheet Chrome

/// 统一 macOS 26 Tahoe Liquid Glass 弹窗底板：
/// 清除系统不透明灰框（`.presentationBackground(.clear)`），并以 `.ultraThinMaterial`
/// + 自适应柔雾层 + `.glassEffect(.regular, in: .rect)` + 顶部微高光边提供明暗双模式高对比度通透感。
struct NetlasLiquidGlassSheetModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                    Rectangle()
                        .fill(
                            NetlasTheme.Surface.surfaceRaised
                                .opacity(colorScheme == .dark ? 0.56 : 0.74)
                        )
                }
                .glassEffect(.regular, in: .rect)
                .ignoresSafeArea()
            }
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(
                        Color.white.opacity(colorScheme == .dark ? 0.14 : 0.72)
                    )
                    .frame(height: 0.75)
                    .allowsHitTesting(false)
            }
            .presentationBackground(.clear)
    }
}

extension View {
    /// 应用 Netlas 统一的 macOS 26 Tahoe Liquid Glass 弹窗底板。
    func netlasLiquidGlassSheet() -> some View {
        modifier(NetlasLiquidGlassSheetModifier())
    }
}
