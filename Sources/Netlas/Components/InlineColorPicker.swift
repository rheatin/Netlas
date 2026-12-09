import SwiftUI

/// 内置取色区：在编辑案件的 sheet 内原地展开，不打开系统取色面板、不另开窗口。
/// SV 方块 + 色相条 + hex 输入 + 常用色块；拖动与输入都经 HSBColor 换算后实时回写绑定，
/// 编辑器标题胶囊、颜色格与最终存储的 customColorHex 随之同步。
struct InlineColorPicker: View {
    @Binding var hsb: HSBColor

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
                    .position(
                        x: hsb.saturation * size.width,
                        y: (1 - hsb.brightness) * size.height
                    )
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
            ZStack {
                LinearGradient(colors: Self.hueGradientColors, startPoint: .leading, endPoint: .trailing)
                Circle()
                    .fill(pureHueColor)
                    .frame(width: 14, height: 14)
                    .overlay {
                        Circle().strokeBorder(Color.white, lineWidth: 2)
                    }
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .position(x: hsb.hue * size.width, y: size.height / 2)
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

    private var hexRow: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 5)
                .fill(currentColor)
                .frame(width: 22, height: 22)
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
                }

            HStack(spacing: 2) {
                Text("#")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                TextField(text: $hexText, prompt: Text("RRGGBB")) {
                    EmptyView()
                }
                .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(width: 62)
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
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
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

    private var quickSwatches: some View {
        HStack(spacing: 8) {
            ForEach(Self.quickHexes, id: \.self) { hex in
                if let swatch = HSBColor(hex: hex) {
                    Button {
                        hsb = swatch
                    } label: {
                        Circle()
                            .fill(Color(hue: swatch.hue, saturation: swatch.saturation, brightness: swatch.brightness))
                            .frame(width: 18, height: 18)
                            .overlay {
                                if hsb.hex == hex {
                                    Circle()
                                        .strokeBorder(Color.primary.opacity(0.55), lineWidth: 1.5)
                                        .padding(-2.5)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("常用色 \(hex)")
                }
            }
            Spacer()
        }
    }
}
