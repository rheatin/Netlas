import SwiftUI

/// 可搜索弹出选择器的通用条目模型。
struct SearchablePickerItem<ID: Hashable>: Identifiable {
    let id: ID
    let title: String
    var subtitle: String? = nil
    var trailingText: String? = nil
    var sectionTitle: String? = nil
    var systemImage: String? = nil
    var iconColor: Color = .secondary
    /// 可选彩色圆点（例如案件标识色），与 `systemImage` 互斥或优先展示圆点。
    var badgeColor: Color? = nil
    var isDisabled: Bool = false
    /// 除 `title` / `subtitle` / `trailingText` 外参与检索匹配的补充文本（如档案号、案号、别名、律所、电话）。
    var searchTokens: [String] = []

    func matches(trimmedQuery: String) -> Bool {
        guard !trimmedQuery.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(trimmedQuery) { return true }
        if let subtitle, subtitle.localizedCaseInsensitiveContains(trimmedQuery) { return true }
        if let trailingText, trailingText.localizedCaseInsensitiveContains(trimmedQuery) { return true }
        return searchTokens.contains { $0.localizedCaseInsensitiveContains(trimmedQuery) }
    }
}

/// 面向长列表（68+ 案件、181+ 人员、500+ 节点）的通用可搜索 Popover 列表：
/// - 弹出时自动聚焦顶部搜索框；
/// - 单次 `ScrollViewReader` + `ScrollView` + `LazyVStack` 渲染（不使用 `ViewThatFits` 双重实例化）；
/// - 完整支持 `↑` / `↓` 方向键高亮、`↩` 回车确认、`Esc` 取消；
/// - 可选分组标题、图标/色点、副标题、尾标、当前选中对勾，以及底部快速新建动作。
struct SearchablePickerPopover<ID: Hashable>: View {
    let items: [SearchablePickerItem<ID>]
    let selectedID: ID?
    var searchPlaceholder: String = "搜索…"
    var emptyText: String = "未找到匹配项"
    var width: CGFloat = 280
    var maxListHeight: CGFloat = 280
    var customMatcher: ((ID, String) -> Bool)? = nil
    var quickCreateLabel: ((String) -> String)? = nil
    var onQuickCreate: ((String) -> Void)? = nil
    let onSelect: (ID) -> Void
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var highlightedIndex = 0
    @State private var keyboardScrollToken = 0
    @State private var didCompleteAction = false
    @FocusState private var isSearchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredItems: [SearchablePickerItem<ID>] {
        let q = trimmedQuery
        guard !q.isEmpty else { return items }
        if let customMatcher {
            return items.filter { customMatcher($0.id, q) }
        }
        return items.filter { $0.matches(trimmedQuery: q) }
    }

    private var resolvedMaxListHeight: CGFloat {
        let count = max(1, filteredItems.count)
        let hasSections = filteredItems.contains { $0.sectionTitle != nil }
        let estimatedPerRow: CGFloat = filteredItems.contains(where: { $0.subtitle != nil }) ? 42 : 30
        let sectionPad: CGFloat = hasSections ? 28 : 0
        let estimated = CGFloat(count) * estimatedPerRow + sectionPad + 12
        return min(maxListHeight, max(64, estimated))
    }

    var body: some View {
        let visibleItems = filteredItems
        VStack(spacing: 0) {
            searchHeader
            Divider().opacity(0.65)

            if visibleItems.isEmpty {
                VStack(spacing: NetlasTheme.Space.s6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 16, weight: .light))
                        .foregroundStyle(NetlasTheme.Text.tertiary)
                    Text(emptyText)
                        .font(NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 84)
            } else {
                ScrollViewReader { scrollProxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                                let previousSection = index > 0 ? visibleItems[index - 1].sectionTitle : nil
                                if let sectionTitle = item.sectionTitle, sectionTitle != previousSection {
                                    if index > 0 {
                                        Divider().padding(.vertical, 3)
                                    }
                                    Text(sectionTitle)
                                        .font(NetlasTheme.TypeScale.captionCompact.weight(.semibold))
                                        .foregroundStyle(NetlasTheme.Text.tertiary)
                                        .padding(.horizontal, NetlasTheme.Space.s8)
                                        .padding(.top, index == 0 ? 2 : 0)
                                        .padding(.bottom, 2)
                                }

                                SearchablePickerOptionRow(
                                    title: item.title,
                                    subtitle: item.subtitle,
                                    trailingText: item.trailingText,
                                    systemImage: item.systemImage,
                                    iconColor: item.iconColor,
                                    badgeColor: item.badgeColor,
                                    isSelected: selectedID == item.id,
                                    isHighlighted: index == highlightedIndex,
                                    isDisabled: item.isDisabled
                                ) {
                                    confirmSelection(item: item)
                                }
                                .id(item.id)
                            }
                        }
                        .padding(NetlasTheme.Space.s6)
                    }
                    .frame(height: resolvedMaxListHeight)
                    .onChange(of: keyboardScrollToken) { _, _ in
                        let current = filteredItems
                        guard current.indices.contains(highlightedIndex) else { return }
                        scrollProxy.scrollTo(current[highlightedIndex].id, anchor: .center)
                    }
                }
            }

            if !trimmedQuery.isEmpty, let onQuickCreate {
                Divider().opacity(0.65)
                quickCreateFooter(query: trimmedQuery, action: onQuickCreate)
            }
        }
        .frame(width: width)
        .onAppear {
            didCompleteAction = false
            resetHighlightToSelectedOrFirst(in: filteredItems)
            keyboardScrollToken &+= 1
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
        .onChange(of: query) { _, _ in
            resetHighlightToSelectedOrFirst(in: filteredItems)
        }
        .onKeyPress(.downArrow) {
            moveHighlight(by: 1, in: filteredItems)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(by: -1, in: filteredItems)
            return .handled
        }
        .onKeyPress(.return, phases: .down) { _ in
            guard !isSearchFocused else { return .ignored }
            confirmHighlighted(in: filteredItems)
            return .handled
        }
        .onKeyPress(.escape) {
            closePopover()
            return .handled
        }
        .onExitCommand {
            closePopover()
        }
    }

    private var searchHeader: some View {
        HStack(spacing: NetlasTheme.Space.s6) {
            Image(systemName: "magnifyingglass")
                .font(NetlasTheme.TypeScale.caption)
                .foregroundStyle(NetlasTheme.Text.secondary)

            TextField(searchPlaceholder, text: $query)
                .textFieldStyle(.plain)
                .font(NetlasTheme.TypeScale.bodySmall)
                .focused($isSearchFocused)
                .onSubmit {
                    confirmHighlighted(in: filteredItems)
                }

            if !query.isEmpty {
                Button {
                    query = ""
                    isSearchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NetlasTheme.Text.secondary)
                }
                .buttonStyle(NetlasInteractiveButtonStyle(
                    role: .ghost,
                    shape: .circle,
                    horizontalPadding: 4,
                    verticalPadding: 4
                ))
                .help("清空搜索")
            }
        }
        .padding(.horizontal, NetlasTheme.Space.s8)
        .frame(height: 28)
        .background(NetlasTheme.Surface.input, in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                .strokeBorder(
                    isSearchFocused ? NetlasTheme.Control.focusRing : NetlasTheme.Stroke.subtle,
                    lineWidth: 1
                )
        }
        .padding(NetlasTheme.Space.s8)
    }

    private func quickCreateFooter(query: String, action: @escaping (String) -> Void) -> some View {
        let label = quickCreateLabel?(query) ?? "+ 新建「\(query)」"
        return Button {
            guard !didCompleteAction else { return }
            didCompleteAction = true
            action(query)
            onDismiss()
        } label: {
            HStack(spacing: NetlasTheme.Space.s6) {
                Image(systemName: "plus.circle.fill")
                    .font(NetlasTheme.TypeScale.bodySmallSemibold)
                    .foregroundStyle(Color.accentColor)
                Text(label)
                    .font(NetlasTheme.TypeScale.bodySmallMedium)
                    .foregroundStyle(Color.accentColor)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, NetlasTheme.Space.s6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(NetlasInteractiveButtonStyle(
            role: .ghost,
            shape: .roundedRect(NetlasTheme.Radius.sm),
            horizontalPadding: NetlasTheme.Space.s4,
            verticalPadding: NetlasTheme.Space.s2,
            fillsWidth: true
        ))
        .padding(NetlasTheme.Space.s6)
    }

    private func resetHighlightToSelectedOrFirst(in items: [SearchablePickerItem<ID>]) {
        if let selectedID,
           let selectedIdx = items.firstIndex(where: { $0.id == selectedID && !$0.isDisabled }) {
            highlightedIndex = selectedIdx
        } else if let firstEnabled = items.firstIndex(where: { !$0.isDisabled }) {
            highlightedIndex = firstEnabled
        } else {
            highlightedIndex = 0
        }
    }

    private func moveHighlight(by delta: Int, in items: [SearchablePickerItem<ID>]) {
        guard !items.isEmpty else { return }
        var next = max(0, min(items.count - 1, highlightedIndex + delta))
        if items[next].isDisabled {
            let step = delta >= 0 ? 1 : -1
            var probe = next
            while items.indices.contains(probe) && items[probe].isDisabled {
                probe += step
            }
            if items.indices.contains(probe) {
                next = probe
            } else {
                return
            }
        }
        highlightedIndex = next
        keyboardScrollToken &+= 1
    }

    private func confirmHighlighted(in items: [SearchablePickerItem<ID>]) {
        guard !didCompleteAction else { return }
        if items.indices.contains(highlightedIndex), !items[highlightedIndex].isDisabled {
            confirmSelection(item: items[highlightedIndex])
            return
        }
        if items.isEmpty, !trimmedQuery.isEmpty, let onQuickCreate {
            didCompleteAction = true
            onQuickCreate(trimmedQuery)
            onDismiss()
        }
    }

    private func confirmSelection(item: SearchablePickerItem<ID>) {
        guard !didCompleteAction, !item.isDisabled else { return }
        didCompleteAction = true
        onSelect(item.id)
        onDismiss()
    }

    private func closePopover() {
        guard !didCompleteAction else { return }
        didCompleteAction = true
        onDismiss()
    }
}

private struct SearchablePickerOptionRow: View, Equatable {
    let title: String
    let subtitle: String?
    let trailingText: String?
    let systemImage: String?
    let iconColor: Color
    let badgeColor: Color?
    let isSelected: Bool
    let isHighlighted: Bool
    let isDisabled: Bool
    let onSelect: () -> Void

    @State private var isHovered = false

    static func == (lhs: SearchablePickerOptionRow, rhs: SearchablePickerOptionRow) -> Bool {
        lhs.title == rhs.title
            && lhs.subtitle == rhs.subtitle
            && lhs.trailingText == rhs.trailingText
            && lhs.systemImage == rhs.systemImage
            && lhs.iconColor == rhs.iconColor
            && lhs.badgeColor == rhs.badgeColor
            && lhs.isSelected == rhs.isSelected
            && lhs.isHighlighted == rhs.isHighlighted
            && lhs.isDisabled == rhs.isDisabled
    }

    var body: some View {
        Button {
            guard !isDisabled else { return }
            onSelect()
        } label: {
            HStack(spacing: NetlasTheme.Space.s8) {
                if let badgeColor {
                    Circle()
                        .fill(badgeColor)
                        .frame(width: 8, height: 8)
                        .frame(width: 15, alignment: .center)
                } else if let systemImage {
                    Image(systemName: systemImage)
                        .font(NetlasTheme.TypeScale.caption)
                        .foregroundStyle(isDisabled ? Color.secondary.opacity(0.45) : (isSelected ? Color.accentColor : iconColor))
                        .frame(width: 15, alignment: .center)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(isSelected ? NetlasTheme.TypeScale.bodySmallSemibold : NetlasTheme.TypeScale.bodySmall)
                        .foregroundStyle(isDisabled ? NetlasTheme.Text.tertiary : NetlasTheme.Text.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if let subtitle {
                        Text(subtitle)
                            .font(NetlasTheme.TypeScale.captionCompactRegular)
                            .foregroundStyle(NetlasTheme.Text.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }

                Spacer(minLength: 8)

                if let trailingText {
                    Text(trailingText)
                        .font(NetlasTheme.TypeScale.captionCompact)
                        .monospacedDigit()
                        .foregroundStyle(NetlasTheme.Text.secondary)
                        .lineLimit(1)
                }

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.horizontal, NetlasTheme.Space.s8)
            .padding(.vertical, subtitle == nil ? 5 : 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .fill(rowBackground)
            )
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { isHovered = $0 }
    }

    private var rowBackground: Color {
        if isHovered && !isDisabled {
            return Color.accentColor.opacity(0.14)
        }
        if isHighlighted && !isDisabled {
            return Color.accentColor.opacity(0.10)
        }
        if isSelected {
            return NetlasTheme.Control.fill
        }
        return .clear
    }
}

// MARK: - Trigger Wrappers

/// 与 `CapsuleMenuButton` 视觉同源的 24pt 胶囊可搜索下拉按钮。
struct SearchableCapsulePickerButton<ID: Hashable>: View {
    let title: String
    var leadingSystemImage: String? = nil
    var isActive: Bool = false
    var accentColor: Color = .accentColor
    var maxTextWidth: CGFloat? = nil
    var horizontalPadding: CGFloat = 9
    var arrowEdge: Edge = .bottom
    var popoverWidth: CGFloat = 280
    var popoverMaxHeight: CGFloat = 300
    var isDisabled: Bool = false
    var isFlush: Bool = false

    let items: [SearchablePickerItem<ID>]
    let selectedID: ID?
    var searchPlaceholder: String = "搜索…"
    var emptyText: String = "未找到匹配项"
    var customMatcher: ((ID, String) -> Bool)? = nil
    var quickCreateLabel: ((String) -> String)? = nil
    var onQuickCreate: ((String) -> Void)? = nil
    let onSelect: (ID) -> Void

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            isPresented.toggle()
        } label: {
            HStack(spacing: 4) {
                if let leadingSystemImage {
                    Image(systemName: leadingSystemImage)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isActive ? accentColor : .secondary)
                }

                Text(title)
                    .font(isActive ? NetlasTheme.TypeScale.caption.weight(.semibold) : NetlasTheme.TypeScale.caption)
                    .foregroundStyle(isActive ? accentColor : NetlasTheme.Text.primary.opacity(0.84))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: maxTextWidth, alignment: .leading)

                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(isActive ? accentColor.opacity(0.85) : NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, horizontalPadding)
            .frame(height: 24)
            .background(
                Capsule().fill(
                    isFlush
                        ? (isActive
                            ? accentColor.opacity(isHovered || isPresented ? 0.20 : 0.14)
                            : (isHovered || isPresented ? NetlasTheme.Control.hover : .clear))
                        : (isActive
                            ? accentColor.opacity(isHovered || isPresented ? 0.20 : 0.14)
                            : (isHovered || isPresented ? NetlasTheme.Control.hover : NetlasTheme.Control.fill))
                )
            )
            .overlay {
                if !isFlush {
                    Capsule().strokeBorder(
                        isActive
                            ? NetlasTheme.Stroke.accent(accentColor)
                            : (isHovered || isPresented ? NetlasTheme.Stroke.standard : NetlasTheme.Stroke.subtle),
                        lineWidth: 1
                    )
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            SearchablePickerPopover(
                items: items,
                selectedID: selectedID,
                searchPlaceholder: searchPlaceholder,
                emptyText: emptyText,
                width: popoverWidth,
                maxListHeight: popoverMaxHeight,
                customMatcher: customMatcher,
                quickCreateLabel: quickCreateLabel,
                onQuickCreate: onQuickCreate,
                onSelect: onSelect,
                onDismiss: { isPresented = false }
            )
        }
    }
}

/// 与表单子卡片输入面等高（28pt）的圆角可搜索下拉选择框。
struct SearchableSubCardPickerButton<ID: Hashable>: View {
    let title: String
    var isPlaceholder: Bool = false
    var arrowEdge: Edge = .bottom
    var popoverWidth: CGFloat = 290
    var popoverMaxHeight: CGFloat = 280
    var isDisabled: Bool = false

    let items: [SearchablePickerItem<ID>]
    let selectedID: ID?
    var searchPlaceholder: String = "搜索…"
    var emptyText: String = "未找到匹配项"
    var customMatcher: ((ID, String) -> Bool)? = nil
    var quickCreateLabel: ((String) -> String)? = nil
    var onQuickCreate: ((String) -> Void)? = nil
    let onSelect: (ID) -> Void

    @State private var isPresented = false
    @State private var isHovered = false

    var body: some View {
        Button {
            guard !isDisabled else { return }
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(NetlasTheme.TypeScale.bodySmall)
                    .foregroundStyle(isPlaceholder ? NetlasTheme.Text.secondary : NetlasTheme.Text.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NetlasTheme.Text.secondary)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, minHeight: 28, maxHeight: 28, alignment: .leading)
            .background(
                NetlasTheme.Surface.input,
                in: RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous)
                    .strokeBorder(
                        isPresented ? NetlasTheme.Control.focusRing : Color.secondary.opacity(isHovered ? 0.34 : 0.20),
                        lineWidth: 1
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: NetlasTheme.Radius.sm, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.5 : 1)
        .onHover { isHovered = $0 }
        .popover(isPresented: $isPresented, arrowEdge: arrowEdge) {
            SearchablePickerPopover(
                items: items,
                selectedID: selectedID,
                searchPlaceholder: searchPlaceholder,
                emptyText: emptyText,
                width: popoverWidth,
                maxListHeight: popoverMaxHeight,
                customMatcher: customMatcher,
                quickCreateLabel: quickCreateLabel,
                onQuickCreate: onQuickCreate,
                onSelect: onSelect,
                onDismiss: { isPresented = false }
            )
        }
    }
}
