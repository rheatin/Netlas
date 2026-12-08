import SwiftUI

/// 自绘月历日期选择器，替代系统 graphical DatePicker：
/// 中文「2026年12月」标题、星期头 一二三四五六日（周一起始）、‹ › 翻月、
/// 今日描环、选中日填充，点选即回写（保留原时刻）并回调关闭。
/// 尺寸按内容排布（7 列 × 32pt），不留死空白。
struct CalendarDatePicker: View {
    @Binding var selection: Date
    var onPick: (() -> Void)? = nil

    @State private var displayedMonth: Date

    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = Locale(identifier: "zh_CN")
        cal.firstWeekday = 2 // 周一起始
        return cal
    }()

    private let cellSize: CGFloat = 32
    private let cellSpacing: CGFloat = 2

    init(selection: Binding<Date>, onPick: (() -> Void)? = nil) {
        _selection = selection
        self.onPick = onPick
        _displayedMonth = State(initialValue: selection.wrappedValue)
    }

    var body: some View {
        VStack(spacing: 8) {
            header
            weekdayHeader
            grid
        }
        .onAppear { displayedMonth = selection }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 4) {
            Text(monthTitle)
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
            Spacer()
            navButton(systemImage: "chevron.left") { shiftMonth(-1) }
            Button("今天") { jumpToToday() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
            navButton(systemImage: "chevron.right") { shiftMonth(1) }
        }
    }

    private var monthTitle: String {
        let comps = calendar.dateComponents([.year, .month], from: displayedMonth)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }

    private func navButton(systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.primary.opacity(0.055), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Grid

    private var weekdayHeader: some View {
        HStack(spacing: cellSpacing) {
            ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { label in
                Text(label)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: cellSize, height: 16)
            }
        }
    }

    private var grid: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.fixed(cellSize), spacing: cellSpacing), count: 7),
            spacing: cellSpacing
        ) {
            ForEach(Array(monthDays.enumerated()), id: \.offset) { _, date in
                dayCell(date)
            }
        }
    }

    /// 当前显示月份的 6 行 × 7 列日期（周一起始，含邻月补位）。
    private var monthDays: [Date] {
        guard let monthStart = calendar.date(
            from: calendar.dateComponents([.year, .month], from: displayedMonth)
        ) else { return [] }
        let weekday = calendar.component(.weekday, from: monthStart)
        let leading = (weekday - calendar.firstWeekday + 7) % 7
        guard let firstCell = calendar.date(byAdding: .day, value: -leading, to: monthStart) else {
            return []
        }
        return (0..<42).compactMap { calendar.date(byAdding: .day, value: $0, to: firstCell) }
    }

    private func dayCell(_ date: Date) -> some View {
        let isSelected = calendar.isDate(date, inSameDayAs: selection)
        let isToday = calendar.isDateInToday(date)
        let inMonth = calendar.isDate(date, equalTo: displayedMonth, toGranularity: .month)
        return Button {
            pick(date)
        } label: {
            Text("\(calendar.component(.day, from: date))")
                .font(.system(size: 12.5, weight: isSelected || isToday ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(
                    isSelected ? Color.white
                        : inMonth ? Color.primary
                        : Color.secondary.opacity(0.45)
                )
                .frame(width: cellSize, height: cellSize)
                .background {
                    if isSelected {
                        Circle().fill(Color.accentColor)
                    }
                }
                .overlay {
                    if isToday && !isSelected {
                        Circle().strokeBorder(Color.accentColor.opacity(0.8), lineWidth: 1.2)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Actions

    private func pick(_ day: Date) {
        let time = calendar.dateComponents([.hour, .minute, .second], from: selection)
        var comps = calendar.dateComponents([.year, .month, .day], from: day)
        comps.hour = time.hour
        comps.minute = time.minute
        comps.second = time.second
        if let newDate = calendar.date(from: comps) {
            selection = newDate
        }
        onPick?()
    }

    private func shiftMonth(_ delta: Int) {
        if let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) {
            displayedMonth = next
        }
    }

    private func jumpToToday() {
        displayedMonth = Date()
    }
}
