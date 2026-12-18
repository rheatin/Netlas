import SwiftUI

/// 内置取色区：在编辑案件的 sheet 内原地展开，不打开系统取色面板、不另开窗口。
/// SV 方块 + 色相条 + hex 输入 + 常用色块；拖动与输入都经 HSBColor 换算后实时回写绑定，
/// 编辑器标题胶囊、颜色格与最终存储的 customColorHex 随之同步。
struct InlineColorPicker: View {
    @Binding var hsb: HSBColor
    /// 最近用过的自定义颜色（最近优先，最多 6 个）；为空时不显示该行。
    var recentHexes: [String] = []

    @State private var hexText: String = ""
    @State private var hexInvalid = false
    @FocusState private var hexFocused: Bool

    /// 常用色快捷块：暖色为主 + 两个中性色，与 app 设计语言一致。
    private static let quickHexes = [
        "#E85C29", "#D97706", "#A16207", "#65A30D",
        "#0F766E", "#9F1239", "#78716C", "#292524",
    ]

    private static let hueGradientColors: [Color] =
        (0...6).map { Color(hue: Double($0) / 6.0, saturation: 1, brightness: 1) }

    private var currentColor: Color {
        Color(hue: hsb.hue, saturation: hsb.saturation, brightness: hsb.brightness)
    }

    private var pureHueColor: Color {
        Color(hue: hsb.hue, saturation: 1, brightness: 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            saturationBrightnessSquare
            hueBar
            hexRow
            recentSwatches
            quickSwatches
        }
        .onAppear {
            hexText = String(hsb.hex.dropFirst())
        }
        .onChange(of: hsb) { _, newValue in
            // 拖动取色时同步 hex 文本；正在手输时不覆盖用户输入。
            if !hexFocused {
                hexText = String(newValue.hex.dropFirst())
                hexInvalid = false
            }
        }
    }

    // MARK: - SV 方块

    private var saturationBrightnessSquare: some View {
        GeometryReader { geo in
            let size = geo.size
            let inset: CGFloat = 8
            let thumbX = inset + hsb.saturation * max(0, size.width - inset * 2)
            let thumbY = inset + (1 - hsb.brightness) * max(0, size.height - inset * 2)
            ZStack {
                LinearGradient(colors: [.white, pureHueColor], startPoint: .leading, endPoint: .trailing)
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                Circle()
                    .fill(currentColor)
                    .frame(width: 16, height: 16)
                    .overlay {
                        Circle().strokeBorder(Color.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .position(x: thumbX, y: thumbY)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let sb = HSBColor.saturationBrightness(
                            x: Double(value.location.x),
                            y: Double(value.location.y),
                            width: Double(size.width),
                            height: Double(size.height)
                        )
                        hsb.saturation = sb.saturation
                        hsb.brightness = sb.brightness
                    }
            )
        }
        .frame(height: 118)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        }
        .accessibilityLabel("饱和度与明度取色区")
    }

    // MARK: - 色相条

    private var hueBar: some View {
        GeometryReader { geo in
            let size = geo.size
            let inset: CGFloat = 7
            let thumbX = inset + hsb.hue * max(0, size.width - inset * 2)
            ZStack {
                LinearGradient(colors: Self.hueGradientColors, startPoint: .leading, endPoint: .trailing)
                Circle()
                    .fill(pureHueColor)
                    .frame(width: 14, height: 14)
                    .overlay {
                        Circle().strokeBorder(Color.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .position(x: thumbX, y: size.height / 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        hsb.hue = HSBColor.hue(x: Double(value.location.x), width: Double(size.width))
                    }
            )
        }
        .frame(height: 14)
        .clipShape(Capsule())
        .overlay {
            Capsule()
                .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
        }
        .accessibilityLabel("色相条")
    }

    // MARK: - hex 输入

    /// hex 行与常用色行共用 24pt 行高网格：当前色块 24×24、输入药丸高 24、
    /// hex 文本等宽 12.5、输入框宽固定 52（6 位色值恒宽，不随内容跳动），
    /// 三者垂直居中在同一基线上（2026-12-09 对齐修复，此前色块 22 / 药丸约 30 高矮不一）。
    private var hexRow: some View {
        HStack(alignment: .center, spacing: 8) {
            RoundedRectangle(cornerRadius: 6)
                .fill(currentColor)
                .frame(width: 24, height: 24)
                .overlay {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                }

            HStack(spacing: 3) {
                Text("#")
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundStyle(.secondary)
                TextField(text: $hexText, prompt: Text("RRGGBB")) {
                    EmptyView()
                }
                .textFieldStyle(.plain)
                    .font(.system(size: 13, design: .monospaced))
                    .frame(width: 52)
                    .focused($hexFocused)
                    .onSubmit { commitHex() }
                    .onChange(of: hexText) { _, newText in
                        if hexInvalid { hexInvalid = false }
                        // 焦点在输入框内且内容已成合法 hex 时即时生效：这样回车
                        // 即使先触发 sheet 的默认保存动作，存的也是新颜色。
                        if hexFocused, let parsed = HSBColor(hex: newText), parsed != hsb {
                            hsb = parsed
                        }
                    }
                    .onChange(of: hexFocused) { _, focused in
                        // 失焦时若文本不是合法色值，回滚到当前颜色，避免残留错值。
                        if !focused, HSBColor(hex: hexText) == nil {
                            hexText = String(hsb.hex.dropFirst())
                            hexInvalid = false
                        }
                    }
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(
                        hexInvalid ? Color.red.opacity(0.65) : Color.secondary.opacity(0.14),
                        lineWidth: 1
                    )
            }

            if hexInvalid {
                Text("色值无效")
                    .font(.caption2)
                    .foregroundStyle(.red)
            }

            Spacer()
        }
        .frame(height: 24)
    }

    private func commitHex() {
        if let parsed = HSBColor(hex: hexText) {
            hsb = parsed
            hexInvalid = false
            hexText = String(parsed.hex.dropFirst())
        } else {
            hexInvalid = true
        }
    }

    // MARK: - 常用色块

    /// 单个色块按钮（最近用过与常用色共用）：20pt 圆，选中时外加一圈描边。
    private func swatchButton(hex: String, label: String) -> some View {
        let swatch = HSBColor(hex: hex)
        return Button {
            if let swatch { hsb = swatch }
        } label: {
            Circle()
                .fill(swatch.map { Color(hue: $0.hue, saturation: $0.saturation, brightness: $0.brightness) } ?? Color.clear)
                .frame(width: 20, height: 20)
                .overlay {
                    if hsb.hex == hex {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1.5)
                            .padding(-2.5)
                    }
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label) \(hex)")
    }

    /// 最近用过：保存过项目的自定义色自动记录，最近优先；点一下即选。
    @ViewBuilder
    private var recentSwatches: some View {
        if !recentHexes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("最近用过")
                    .font(NetlasTheme.TypeScale.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .center, spacing: 8) {
                    ForEach(recentHexes, id: \.self) { hex in
                        swatchButton(hex: hex, label: "最近用过")
                    }
                    Spacer()
                }
                .frame(height: 24)
            }
        }
    }

    private var quickSwatches: some View {
        HStack(alignment: .center, spacing: 8) {
            ForEach(Self.quickHexes, id: \.self) { hex in
                swatchButton(hex: hex, label: "常用色")
            }
            Spacer()
        }
        .frame(height: 24)
    }
}
