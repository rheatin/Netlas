import Foundation

/// 自绘取色器的纯逻辑：HSB 颜色与 `#RRGGBB` 互转、拖动坐标 → 色值映射。
/// 视图层（InlineColorPicker）只负责渲染与手势，换算全部收口到这里以便单测。
struct HSBColor: Equatable {
    var hue: Double        // 0...1
    var saturation: Double // 0...1
    var brightness: Double // 0...1

    init(hue: Double, saturation: Double, brightness: Double) {
        self.hue = hue.clampedTo01
        self.saturation = saturation.clampedTo01
        self.brightness = brightness.clampedTo01
    }

    /// 由 `#RRGGBB` 解析（校验与 RGBHex 同一套规则）；非法输入返回 nil。
    init?(hex: String) {
        guard let rgb = RGBHex.components(from: hex) else { return nil }
        self.init(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    init(red: Double, green: Double, blue: Double) {
        let maxC = max(red, green, blue)
        let minC = min(red, green, blue)
        let delta = maxC - minC
        var degrees: Double = 0
        if delta > 0 {
            if maxC == red {
                degrees = 60 * ((green - blue) / delta)
                if degrees < 0 { degrees += 360 }
            } else if maxC == green {
                degrees = 60 * ((blue - red) / delta + 2)
            } else {
                degrees = 60 * ((red - green) / delta + 4)
            }
        }
        self.hue = degrees / 360
        self.saturation = maxC == 0 ? 0 : delta / maxC
        self.brightness = maxC
    }

    var rgbComponents: (red: Double, green: Double, blue: Double) {
        guard hue.isFinite, saturation.isFinite, brightness.isFinite else { return (0, 0, 0) }
        if saturation == 0 { return (brightness, brightness, brightness) }
        let h = (hue - hue.rounded(.down)) * 6
        let f = h - h.rounded(.down)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * f)
        let t = brightness * (1 - saturation * (1 - f))
        switch Int(h) % 6 {
        case 0: return (brightness, t, p)
        case 1: return (q, brightness, p)
        case 2: return (p, brightness, t)
        case 3: return (p, q, brightness)
        case 4: return (t, p, brightness)
        default: return (brightness, p, q)
        }
    }

    var hex: String {
        let rgb = rgbComponents
        return RGBHex.string(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }

    /// SV 方块内的指针坐标 → (saturation, brightness)：x 向右饱和递增，y 向下明度递减，越界钳制。
    static func saturationBrightness(
        x: Double, y: Double, width: Double, height: Double
    ) -> (saturation: Double, brightness: Double) {
        guard width > 0, height > 0 else { return (0, 0) }
        return ((x / width).clampedTo01, (1 - y / height).clampedTo01)
    }

    /// 色相条内的指针坐标 → hue，越界钳制。
    static func hue(x: Double, width: Double) -> Double {
        guard width > 0 else { return 0 }
        return (x / width).clampedTo01
    }
}

private extension Double {
    var clampedTo01: Double { min(max(self, 0), 1) }
}

/// 最近使用的自定义颜色：最近优先、同色去重、上限 6 个，存于 AppData。
/// 纯逻辑收口于此，视图与存储层只负责调用。
enum RecentCustomColors {
    static let maxCount = 6

    /// 归一化为标准 hex（"#RRGGBB" 大写，与 HSBColor.hex 同口径）；非法返回 nil。
    static func normalized(_ hex: String) -> String? {
        HSBColor(hex: hex)?.hex
    }

    /// 记录一次使用：新颜色置顶，旧同色移除，超出上限截断尾部；非法 hex 原样返回。
    static func recording(_ hex: String, into list: [String]) -> [String] {
        guard let canonical = normalized(hex) else { return list }
        var result = list.filter { normalized($0) != canonical }
        result.insert(canonical, at: 0)
        return Array(result.prefix(maxCount))
    }
}
