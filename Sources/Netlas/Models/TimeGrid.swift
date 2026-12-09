import Foundation

/// 节点时刻的分钟网格：时间编辑器以 1 分钟步进提供完整精度（00–59 任意分钟可选）。
/// 2026-12-09 纠正：Char 的要求是「精确到时分」自动勾选，不是把分钟限制到 10 分档位；
/// 此前的 10 分钟吸附已撤销，`snapped(_:)` 只清零秒数，绝不改动小时/分钟。
enum TimeGrid {
    static let stepMinutes = 1

    /// 归一化时刻：保留原小时与分钟，仅清零秒与小数秒。
    static func snapped(_ date: Date, calendar: Calendar = .current) -> Date {
        let startOfDay = calendar.startOfDay(for: date)
        let comps = calendar.dateComponents([.hour, .minute], from: date)
        let totalMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        return startOfDay.addingTimeInterval(TimeInterval(totalMinutes * 60))
    }
}

/// 时间选择的预设与文本解析：日期弹窗的时间行（预设 chips + 可键入文本框 + 时/分菜单）
/// 与提醒编排器的分钟菜单共用同一套口径，纯逻辑收口于此以便单测。
/// 设计取舍（2026-12-09 Char 点名）：像日历 app 一样给常用时刻预设、时刻可直接键入编辑；
/// 分钟菜单只列疏密结合的常用档，不再是 00–59 的 60 项长菜单，精确分钟靠键入补齐。
enum TimeSelection {
    /// 常用时刻预设（法律实务场景：上午开庭/立案、午间、下午开庭、临近下班）。
    static let presets: [(hour: Int, minute: Int)] = [
        (9, 0), (10, 0), (12, 0), (14, 0), (15, 30), (18, 0),
    ]

    /// 分钟菜单档位：疏密结合（整点与一刻钟加密、其余稀疏）。
    static let minuteMenuSteps: [Int] = [0, 5, 10, 15, 20, 30, 45]

    /// 分钟菜单实际选项：档位 ∪ 当前分钟（当前值不在档位上时也要能显示与回选），升序去重。
    static func minuteMenuOptions(currentMinute: Int) -> [Int] {
        Array(Set(minuteMenuSteps + [currentMinute])).sorted()
    }

    static func format(hour: Int, minute: Int) -> String {
        String(format: "%02d:%02d", hour, minute)
    }

    static func presetLabel(_ preset: (hour: Int, minute: Int)) -> String {
        format(hour: preset.hour, minute: preset.minute)
    }

    static func isPreset(hour: Int, minute: Int) -> Bool {
        presets.contains { $0.hour == hour && $0.minute == minute }
    }

    /// 解析用户键入的时刻文本：接受 "9:37" / "09:37" / "9:5"；
    /// 全角冒号「：」与全角数字先归一化。越界（24:00、9:60）、缺段、多段、
    /// 非数字、空串一律返回 nil（调用方回退到当前值，不改动数据）。
    static func parse(_ raw: String) -> (hour: Int, minute: Int)? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        text = text.replacingOccurrences(of: "：", with: ":")
        // 全角数字（U+FF10–FF19）转半角。
        var normalized = ""
        normalized.unicodeScalars.append(contentsOf: text.unicodeScalars.map { scalar in
            (0xFF10...0xFF19).contains(scalar.value)
                ? (UnicodeScalar(scalar.value - 0xFEE0) ?? scalar)
                : scalar
        })
        text = normalized
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let hour = digitPart(parts[0]),
              let minute = digitPart(parts[1]),
              (0...23).contains(hour),
              (0...59).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    private static func digitPart(_ part: Substring) -> Int? {
        guard (1...2).contains(part.count),
              part.allSatisfy({ $0.isASCII && $0.isNumber })
        else { return nil }
        return Int(part)
    }
}
