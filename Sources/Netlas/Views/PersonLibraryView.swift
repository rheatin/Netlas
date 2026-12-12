import SwiftUI

/// 人员库：全局人员列表 + 人员详情（档案信息 / 关联案件 / 人员关系）。
/// 诉讼地位与归属属于「案件对人员的引用」，不在人员本体上；同一人可在不同案件有不同地位。
struct PersonLibraryView: View {
    private enum ListFilter: String, Identifiable {
        case all
        case organization
        case natural
        case lawyer
        case internalContact
        case conflict

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: return "全部"
            case .organization: return "法人"
            case .natural: return "自然人"
            case .lawyer: return "律师"
            case .internalContact: return "内部"
            case .conflict: return "冲突"
            }
        }
    }

    let store: AppStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var searchText = ""
    @State private var activeFilter: ListFilter = .all
    @State private var editingPersonID: UUID?
    @State private var editName = ""
    @State private var editKind: PersonKind = .natural
    @State private var editPhone = ""
    @State private var editNote = ""
    @State private var editLawFirm = ""
    @State private var editAliasesText = ""
    @State private var newRelationTargetID: UUID?
    @State private var newRelationType: PersonRelationType = .agency
    @State private var newRelationNote = ""
    @State private var relationError: String?
    @State private var showDeleteConfirm = false
    @State private var isAddButtonHovered = false

    private var substantiveConflictPersonCount: Int {
        store.data.persons.reduce(into: 0) { count, person in
            if !store.substantiveInterestConflicts(involvingPerson: person.id).isEmpty {
                count += 1
            }
        }
    }

    private var filteredPersons: [Person] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.data.persons.filter { person in
            if !query.isEmpty && !person.matches(query: query) {
                return false
            }
            switch activeFilter {
            case .all:
                return true
            case .organization:
                return person.kind == .legalEntity || person.kind == .otherOrganization
            case .natural:
                return person.kind == .natural
            case .lawyer:
                return person.kind == .lawyer
            case .internalContact:
                return person.kind == .internalContact
            case .conflict:
                return !store.substantiveInterestConflicts(involvingPerson: person.id).isEmpty
            }
        }
    }

    private var selectedPerson: Person? {
        store.selectedPersonID.flatMap { store.person(id: $0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            listPane
                .frame(width: 284)
            Divider()
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("人员库")
        .onAppear {
            if store.selectedPersonID == nil, let first = filteredPersons.first {
                store.selectedPersonID = first.id
            }
        }
        .onChange(of: store.selectedPersonID, initial: true) { oldID, newID in
            if let oldID, oldID != newID {
                commitEditsIfDirty(forPersonID: oldID)
            }
            loadEditor(for: newID)
        }
        .onChange(of: selectedPerson) { oldValue, newValue in
            if let oldValue, let newValue, oldValue.id == newValue.id, oldValue != newValue {
                loadEditor(for: newValue.id)
            }
        }
        .onDisappear {
            if let editingPersonID {
                commitEditsIfDirty(forPersonID: editingPersonID)
            }
        }
    }

    // MARK: - 列表栏

    private var listPane: some View {
        let conflictTotal = substantiveConflictPersonCount
        let visibleFilters: [ListFilter] = {
            var list: [ListFilter] = [.all, .organization, .natural, .lawyer, .internalContact]
            if conflictTotal > 0 || activeFilter == .conflict {
                list.append(.conflict)
            }
            return list
        }()

        return VStack(spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)

                        TextField("搜索姓名、简称、律所或电话", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))

                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("清空搜索")
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(.quaternary.opacity(0.65), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.primary.opacity(0.09), lineWidth: 1)
                    }

                    Button {
                        if let currentID = editingPersonID {
                            commitEditsIfDirty(forPersonID: currentID)
                        }
                        let defaultKind: PersonKind = switch activeFilter {
                        case .organization: .legalEntity
                        case .lawyer: .lawyer
                        case .internalContact: .internalContact
                        case .all, .natural, .conflict: .natural
                        }
                        let person = store.addPerson(name: "新人员", kind: defaultKind)
                        activeFilter = .all
                        searchText = ""
                        store.selectedPersonID = person.id
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(isAddButtonHovered ? .primary : .secondary)
                            .frame(width: 26, height: 26)
                            .background(
                                Circle().fill(Color.primary.opacity(isAddButtonHovered ? 0.11 : 0.06))
                            )
                            .overlay {
                                Circle().strokeBorder(
                                    Color.primary.opacity(isAddButtonHovered ? 0.18 : 0.11),
                                    lineWidth: 1
                                )
                            }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isAddButtonHovered = $0 }
                    .help("新建人员")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(visibleFilters) { filter in
                            let isSelected = activeFilter == filter
                            let isConflictPill = filter == .conflict
                            let pillTint: Color = isConflictPill ? .red : .accentColor

                            Button {
                                activeFilter = filter
                            } label: {
                                HStack(spacing: 3) {
                                    Text(filter.title)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    if isConflictPill && conflictTotal > 0 {
                                        Text("\(conflictTotal)")
                                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                    }
                                }
                                .foregroundStyle(
                                    isSelected
                                        ? (isConflictPill ? Color.white : pillTint)
                                        : (isConflictPill ? Color.red : Color.secondary)
                                )
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(
                                    Capsule().fill(
                                        isSelected
                                            ? (isConflictPill ? Color.red : pillTint.opacity(0.14))
                                            : (isConflictPill ? Color.red.opacity(0.09) : Color.primary.opacity(0.05))
                                    )
                                )
                                .overlay {
                                    Capsule().strokeBorder(
                                        isSelected
                                            ? pillTint.opacity(isConflictPill ? 0.9 : 0.38)
                                            : (isConflictPill ? Color.red.opacity(0.24) : Color.primary.opacity(0.09)),
                                        lineWidth: 1
                                    )
                                }
                            }
                            .buttonStyle(.plain)
                            .fixedSize()
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 9)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if filteredPersons.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: store.data.persons.isEmpty ? "person.crop.circle.badge.plus" : "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(store.data.persons.isEmpty ? "人员库为空，点右上角 + 新建" : "未找到匹配的人员")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    if activeFilter != .all || !searchText.isEmpty {
                        Button("重置筛选") {
                            activeFilter = .all
                            searchText = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 3) {
                        ForEach(filteredPersons) { person in
                            let allConflicts = store.interestConflicts(involvingPerson: person.id)
                            let substantiveCount = allConflicts.filter { !$0.isSoftHint }.count
                            let softHintCount = allConflicts.count - substantiveCount
                            PersonListRow(
                                person: person,
                                isSelected: store.selectedPersonID == person.id,
                                caseCount: store.referenceCount(forPerson: person.id),
                                conflictCount: substantiveCount,
                                softHintCount: softHintCount,
                                onSelect: { store.selectedPersonID = person.id }
                            )
                            .equatable()
                        }
                    }
                    .padding(8)
                }
                .clipped()
                .scrollEdgeEffectStyle(.none, for: .top)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 详情栏

    @ViewBuilder
    private var detailPane: some View {
        ZStack {
            WarmCanvasBackground()
                .ignoresSafeArea()

            if let person = selectedPerson {
                GeometryReader { proxy in
                    let contentWidth = min(1080, max(320, proxy.size.width - 48))
                    let isTwoColumn = contentWidth >= 740
                    let participations = store.participations(forPerson: person.id)
                    let handlerParticipations = store.handlerParticipations(forPerson: person.id)
                    let relations = store.relations(forPerson: person.id)

                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            heroHeaderCard(
                                person,
                                participations: participations,
                                handlerParticipations: handlerParticipations,
                                relationsCount: relations.count
                            )

                            conflictsSection(person)

                            if isTwoColumn {
                                HStack(alignment: .top, spacing: 18) {
                                    VStack(alignment: .leading, spacing: 18) {
                                        profileInfoCard(person)
                                        relationsCard(person, relations: relations)
                                    }
                                    .frame(width: min(400, contentWidth * 0.42))

                                    casesCard(
                                        person,
                                        participations: participations,
                                        handlerParticipations: handlerParticipations
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                            } else {
                                VStack(alignment: .leading, spacing: 18) {
                                    profileInfoCard(person)
                                    casesCard(
                                        person,
                                        participations: participations,
                                        handlerParticipations: handlerParticipations
                                    )
                                    relationsCard(person, relations: relations)
                                }
                            }
                        }
                        .padding(24)
                        .frame(maxWidth: 1080, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .inspectorTrailingPadding(isOpen: store.selectedNodeID != nil)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "person.2")
                        .font(.system(size: 32, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text("从左侧选择人员查看档案与关联案件")
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // MARK: - Hero Header Card

    private func heroHeaderCard(
        _ person: Person,
        participations: [(project: Project, reference: PartyReference)],
        handlerParticipations: [(project: Project, handler: CaseHandlerReference)],
        relationsCount: Int
    ) -> some View {
        let tint = personKindTint(person.kind)
        let affectedNames = Array(
            Set(participations.map(\.project.name) + handlerParticipations.map(\.project.name))
        ).sorted()

        return elevatedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(tint.opacity(colorScheme == .dark ? 0.22 : 0.13))
                            .frame(width: 42, height: 42)
                        Image(systemName: person.kind.systemImage)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(tint)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(person.name)
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)

                            Text(person.kind.label)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(tint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(tint.opacity(colorScheme == .dark ? 0.20 : 0.12), in: Capsule())
                        }

                        let statsText = "参与 \(participations.count) 案 · 经办 \(handlerParticipations.count) 案 · 关系 \(relationsCount)"
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                if let firm = person.lawFirm.trimmedNonEmpty {
                                    heroMetaPill(icon: "building.columns", text: firm)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                if let phone = person.phone.trimmedNonEmpty {
                                    heroMetaPill(icon: "phone.fill", text: phone)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                heroMetaPill(icon: "briefcase", text: statsText)
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                            VStack(alignment: .leading, spacing: 5) {
                                if person.lawFirm.trimmedNonEmpty != nil || person.phone.trimmedNonEmpty != nil {
                                    HStack(spacing: 6) {
                                        if let firm = person.lawFirm.trimmedNonEmpty {
                                            heroMetaPill(icon: "building.columns", text: firm)
                                        }
                                        if let phone = person.phone.trimmedNonEmpty {
                                            heroMetaPill(icon: "phone.fill", text: phone)
                                        }
                                    }
                                }
                                heroMetaPill(icon: "briefcase", text: statsText)
                            }
                        }
                    }

                    Spacer(minLength: 10)

                    let hasCases = store.caseCount(forPerson: person.id) > 0
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) {
                            filterCasesButton(for: person, disabled: !hasCases)
                            viewInGraphButton(for: person)
                            deletePersonButton
                        }
                        VStack(alignment: .trailing, spacing: 6) {
                            HStack(spacing: 6) {
                                filterCasesButton(for: person, disabled: !hasCases)
                                viewInGraphButton(for: person)
                            }
                            deletePersonButton
                        }
                    }
                }

                if !person.aliases.isEmpty {
                    HStack(spacing: 6) {
                        Text("简称 / 曾用名")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.tertiary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(person.aliases, id: \.self) { alias in
                                    Text(alias)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .confirmationDialog(
            "删除人员「\(person.name)」？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除并移除引用", role: .destructive) {
                editingPersonID = nil
                store.deletePerson(id: person.id)
                store.selectedPersonID = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            if affectedNames.isEmpty {
                Text("该人员未被任何案件引用，删除后同时移除涉及他的人员关系。")
            } else {
                Text("该人员被 \(affectedNames.count) 个案件引用：\(affectedNames.joined(separator: "、"))。删除后这些案件中的当事人/经办人员引用与涉及他的人员关系将一并移除。")
            }
        }
    }

    private func filterCasesButton(for person: Person, disabled: Bool) -> some View {
        Button {
            commitEditsIfDirty(forPersonID: person.id)
            store.filterByPerson(person.id, switchToWorkspace: true)
        } label: {
            Label("筛选此人案件", systemImage: "line.3.horizontal.decrease.circle")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .disabled(disabled)
        .help(disabled ? "该人员暂未关联案件" : "在工作台按此人筛选全部关联案件")
    }

    private func viewInGraphButton(for person: Person) -> some View {
        Button {
            commitEditsIfDirty(forPersonID: person.id)
            store.focusPersonInRelationGraph(person.id)
        } label: {
            Label("在关系图谱查看", systemImage: "network")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
    }

    private var deletePersonButton: some View {
        Button(role: .destructive) {
            showDeleteConfirm = true
        } label: {
            Label("删除", systemImage: "trash")
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
    }

    private func heroMetaPill(icon: String, text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.primary.opacity(0.05), in: Capsule())
    }

    // MARK: - Conflict / Soft-Hint Banners

    @ViewBuilder
    private func conflictsSection(_ person: Person) -> some View {
        let allConflicts = store.interestConflicts(involvingPerson: person.id)
        let substantive = allConflicts.filter { !$0.isSoftHint }
        let softHints = allConflicts.filter(\.isSoftHint)

        if !substantive.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Label("利害冲突预警（\(substantive.count)）", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.red)
                VStack(spacing: 8) {
                    ForEach(substantive) { conflict in
                        conflictRow(conflict, person: person)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.red.opacity(colorScheme == .dark ? 0.12 : 0.07),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.red.opacity(0.28), lineWidth: 1)
            }
        }

        if !softHints.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                Label("关联提示 · 曾代理我方案件（\(softHints.count)）", systemImage: "info.circle.fill")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.orange)
                VStack(spacing: 8) {
                    ForEach(softHints) { hint in
                        conflictRow(hint, person: person)
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                Color.orange.opacity(colorScheme == .dark ? 0.13 : 0.08),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 1)
            }
        }
    }

    private func conflictRow(_ conflict: InterestConflict, person: Person) -> some View {
        let isOurs = conflict.ourPersonID == person.id
        let otherProjectID = isOurs ? conflict.opposingProjectID : conflict.ourProjectID
        let otherProject = store.project(with: otherProjectID)
        let ourProject = conflict.isSoftHint ? store.project(with: conflict.ourProjectID) : nil
        let tint: Color = switch conflict.kind {
        case .direct: .red
        case .relatedParty: .orange
        case .opposingLawyerPriorOurs: .orange
        }

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(conflict.kind.label)
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(tint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tint.opacity(0.14), in: Capsule())

                if conflict.involvesArchivedProject {
                    Text("含归档案")
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 6)

                if conflict.isSoftHint, let ourProject {
                    Button {
                        jumpToProject(ourProject.id)
                    } label: {
                        Text("我方案「\(ourProject.name)」")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.link)
                    .lineLimit(1)
                }

                if let otherProject {
                    Button {
                        jumpToProject(otherProject.id)
                    } label: {
                        Text(conflict.isSoftHint ? "对方案「\(otherProject.name)」" : "跳转「\(otherProject.name)」")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .buttonStyle(.link)
                    .lineLimit(1)
                    .help("跳转到相关案件「\(otherProject.name)」")
                }
            }

            Text(conflict.summary)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 档案信息卡片

    private func profileInfoCard(_ person: Person) -> some View {
        let dirty = isEditorDirty(for: person)
        let showLawFirmField = editKind == .lawyer || editLawFirm.trimmedNonEmpty != nil

        return elevatedCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 7) {
                    Image(systemName: "person.text.rectangle")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("档案信息")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 6)

                    if dirty {
                        Button("保存修改") {
                            saveEdits(for: person)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    } else {
                        Label("已保存", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.tertiary)
                    }
                }

                Divider().opacity(0.6)

                VStack(alignment: .leading, spacing: 12) {
                    labeledField("姓名 / 名称") {
                        TextField("输入姓名或机构全称", text: $editName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(fieldSurface)
                    }

                    HStack(alignment: .top, spacing: 10) {
                        labeledField("主体类型") {
                            CapsuleMenuButton(
                                title: editKind.label,
                                leadingSystemImage: editKind.systemImage,
                                isActive: false,
                                popoverMinWidth: 164
                            ) { dismiss in
                                ForEach(PersonKind.allCases) { kind in
                                    CapsuleMenuOptionRow(
                                        title: kind.label,
                                        systemImage: kind.systemImage,
                                        iconColor: personKindTint(kind),
                                        isSelected: editKind == kind
                                    ) {
                                        editKind = kind
                                        dismiss()
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(width: 134, alignment: .leading)

                        labeledField("联系电话") {
                            TextField("手机号或座机", text: $editPhone)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6.5)
                                .background(fieldSurface)
                        }
                    }

                    if showLawFirmField {
                        labeledField("所属律所") {
                            TextField("如：XX 律师事务所", text: $editLawFirm)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12.5))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6.5)
                                .background(fieldSurface)
                        }
                    }

                    labeledField("简称 / 曾用名") {
                        TextField("多个用逗号或顿号分隔", text: $editAliasesText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(fieldSurface)
                    }

                    labeledField("备注") {
                        TextField("补充说明、对接背景或注意事项…", text: $editNote, axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .lineLimit(2...4)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6.5)
                            .background(fieldSurface)
                    }
                }
            }
            .padding(16)
        }
    }

    private func labeledField<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 4.5) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var fieldSurface: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(Color(nsColor: .textBackgroundColor).opacity(colorScheme == .dark ? 0.65 : 0.92))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.14 : 0.11), lineWidth: 1)
            }
    }

    // MARK: - 人员关系卡片

    private func relationsCard(_ person: Person, relations: [PersonRelation]) -> some View {
        let targets = store.data.persons.filter { $0.id != person.id }
        let selectedTargetName = newRelationTargetID.flatMap { store.person(id: $0)?.name } ?? "选择关联人员"

        return elevatedCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "point.3.connected.trianglepath.dotted")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("人员关系")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    countPill(relations.count)
                    Spacer()
                }

                Divider().opacity(0.6)

                if relations.isEmpty {
                    Text("暂未登记人员关联，可在下方快速建立委托、法定代表人、担保或持股关系。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 4)
                } else {
                    VStack(spacing: 6) {
                        ForEach(relations) { relation in
                            let isOutgoing = relation.fromId == person.id
                            let otherID = isOutgoing ? relation.toId : relation.fromId
                            let otherPerson = store.person(id: otherID)
                            PersonRelationRow(
                                label: isOutgoing ? relation.type.outgoingLabel : relation.type.incomingLabel,
                                otherName: otherPerson?.name ?? "（已删除）",
                                otherKind: otherPerson?.kind,
                                note: relation.note,
                                onOpen: {
                                    commitEditsIfDirty(forPersonID: person.id)
                                    store.openPerson(otherID)
                                },
                                onDelete: {
                                    store.deleteRelation(id: relation.id)
                                }
                            )
                        }
                    }
                }

                if !targets.isEmpty {
                    Divider().opacity(0.55)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("添加关联")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        HStack(spacing: 6) {
                            CapsuleMenuButton(
                                title: selectedTargetName,
                                leadingSystemImage: newRelationTargetID.flatMap { store.person(id: $0)?.kind.systemImage } ?? "person.badge.plus",
                                isActive: newRelationTargetID != nil,
                                maxTextWidth: 148,
                                popoverMinWidth: 210
                            ) { dismiss in
                                ForEach(targets) { target in
                                    CapsuleMenuOptionRow(
                                        title: target.name,
                                        trailingText: target.kind.label,
                                        systemImage: target.kind.systemImage,
                                        iconColor: personKindTint(target.kind),
                                        isSelected: newRelationTargetID == target.id
                                    ) {
                                        newRelationTargetID = target.id
                                        relationError = nil
                                        dismiss()
                                    }
                                }
                            }

                            CapsuleMenuButton(
                                title: newRelationType.label,
                                isActive: false,
                                maxTextWidth: 112,
                                popoverMinWidth: 148
                            ) { dismiss in
                                ForEach(PersonRelationType.allCases) { type in
                                    CapsuleMenuOptionRow(
                                        title: type.label,
                                        isSelected: newRelationType == type
                                    ) {
                                        newRelationType = type
                                        dismiss()
                                    }
                                }
                            }

                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 8) {
                            TextField("备注（可选，如持股比例/担保范围）", text: $newRelationNote)
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5.5)
                                .background(fieldSurface)

                            Button("添加") {
                                guard let targetID = newRelationTargetID else { return }
                                let added = store.addRelation(
                                    fromId: person.id,
                                    toId: targetID,
                                    type: newRelationType,
                                    note: newRelationNote.trimmedNonEmpty
                                )
                                if added == nil {
                                    relationError = "该人员关系已存在"
                                } else {
                                    relationError = nil
                                    newRelationNote = ""
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(newRelationTargetID == nil)
                        }

                        if let relationError {
                            Text(relationError)
                                .font(.system(size: 11))
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - 关联案件卡片（智能分节）

    private func casesCard(
        _ person: Person,
        participations: [(project: Project, reference: PartyReference)],
        handlerParticipations: [(project: Project, handler: CaseHandlerReference)]
    ) -> some View {
        let totalUniqueCases = Set(
            participations.map(\.project.id) + handlerParticipations.map(\.project.id)
        ).count
        let prefersHandlerFirst = person.kind == .lawyer || person.kind == .internalContact

        return elevatedCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 7) {
                    Image(systemName: "briefcase.fill")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("关联案件")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if totalUniqueCases > 0 {
                        countPill(totalUniqueCases)
                    }
                    Spacer()
                }

                Divider().opacity(0.6)

                if participations.isEmpty && handlerParticipations.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "briefcase")
                            .font(.system(size: 26, weight: .light))
                            .foregroundStyle(.tertiary)
                        Text("暂未关联案件")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Text("可在案件编辑页将该人员添加为诉讼当事人、代理律师或内部联系人。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 48)
                } else if participations.isEmpty {
                    handlerCasesBlock(handlerParticipations, showSubheader: true)
                } else if handlerParticipations.isEmpty {
                    partyCasesBlock(participations, showSubheader: true)
                } else if prefersHandlerFirst {
                    handlerCasesBlock(handlerParticipations, showSubheader: true)
                    Divider().opacity(0.5)
                    partyCasesBlock(participations, showSubheader: true)
                } else {
                    partyCasesBlock(participations, showSubheader: true)
                    Divider().opacity(0.5)
                    handlerCasesBlock(handlerParticipations, showSubheader: true)
                }
            }
            .padding(16)
        }
    }

    private func partyCasesBlock(
        _ entries: [(project: Project, reference: PartyReference)],
        showSubheader: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if showSubheader {
                HStack(spacing: 6) {
                    Text("参与案件（\(entries.count)）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("诉讼当事人")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            LazyVStack(spacing: 7) {
                let keyedEntries = entries.map { entry in
                    (
                        id: "\(entry.project.id.uuidString)|\(entry.reference.role?.rawValue ?? "")|\(entry.reference.side?.rawValue ?? "")",
                        entry: entry
                    )
                }
                ForEach(keyedEntries, id: \.id) { item in
                    let entry = item.entry
                    PersonCaseRow(
                        project: entry.project,
                        subtitle: caseMetadataSubtitle(for: entry.project),
                        primaryRoleLabel: entry.reference.role?.label,
                        primaryRoleTint: chipColor(side: entry.reference.side, project: entry.project),
                        secondaryLabel: entry.reference.side?.label,
                        onSelect: { jumpToProject(entry.project.id) }
                    )
                }
            }
        }
    }

    private func handlerCasesBlock(
        _ entries: [(project: Project, handler: CaseHandlerReference)],
        showSubheader: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if showSubheader {
                HStack(spacing: 6) {
                    Text("经办案件（\(entries.count)）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    Text("代理律师 / 内部联系人")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
            }
            LazyVStack(spacing: 7) {
                let keyedEntries = entries.map { entry in
                    (
                        id: "\(entry.project.id.uuidString)|\(entry.handler.role.rawValue)",
                        entry: entry
                    )
                }
                ForEach(keyedEntries, id: \.id) { item in
                    let entry = item.entry
                    PersonCaseRow(
                        project: entry.project,
                        subtitle: caseMetadataSubtitle(for: entry.project),
                        primaryRoleLabel: entry.handler.role.label,
                        primaryRoleTint: handlerRoleColor(entry.handler.role),
                        secondaryLabel: entry.handler.note.trimmedNonEmpty,
                        onSelect: { jumpToProject(entry.project.id) }
                    )
                }
            }
        }
    }

    private func caseMetadataSubtitle(for project: Project) -> String? {
        var parts: [String] = []
        if let archive = project.archiveNumber.trimmedNonEmpty {
            parts.append("档 \(archive)")
        }
        if let stage = project.effectiveStageLabel {
            parts.append(stage)
        }
        if let bp = project.businessProject.trimmedNonEmpty {
            parts.append(bp)
        }
        if parts.isEmpty, let cn = project.effectiveCaseNumber {
            parts.append(cn)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - Helpers & State Sync

    private func elevatedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardSurfaceStyle, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(cardBorderColor, lineWidth: 1)
            }
    }

    private var cardSurfaceStyle: AnyShapeStyle {
        colorScheme == .light
            ? AnyShapeStyle(Color.white.opacity(0.88))
            : AnyShapeStyle(.regularMaterial)
    }

    private var cardBorderColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08)
    }

    private func countPill(_ count: Int) -> some View {
        Text("\(count)")
            .font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 1.5)
            .background(Color.primary.opacity(0.07), in: Capsule())
    }

    private func jumpToProject(_ projectID: UUID) {
        if let currentID = editingPersonID {
            commitEditsIfDirty(forPersonID: currentID)
        }
        store.focusSingleCase(projectID)
        store.selectedProjectID = projectID
        store.requestedView = .list
    }

    private func handlerRoleColor(_ role: CaseHandlerRole) -> Color {
        switch role {
        case .ourLawyer: return .blue
        case .opposingLawyer: return .orange
        case .internalContact: return .teal
        }
    }

    private func chipColor(side: PartySide?, project: Project) -> Color {
        switch side {
        case .ours: return project.displayColor
        case .opposing: return .red
        case .other, nil: return .secondary
        }
    }

    private func parsedAliases(from text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n"))
            .compactMap(\.trimmedNonEmpty)
    }

    private func isEditorDirty(for person: Person) -> Bool {
        guard editingPersonID == person.id else { return false }
        let normalizedName = editName.trimmedNonEmpty ?? person.name
        let normalizedPrimaryKey = normalizedName.lowercased()
        var seen: Set<String> = []
        let normalizedAliases = parsedAliases(from: editAliasesText).compactMap { alias -> String? in
            let key = alias.lowercased()
            guard key != normalizedPrimaryKey, seen.insert(key).inserted else { return nil }
            return alias
        }
        return normalizedName != person.name
            || editKind != person.kind
            || editPhone.trimmedNonEmpty != person.phone.trimmedNonEmpty
            || editNote.trimmedNonEmpty != person.note.trimmedNonEmpty
            || editLawFirm.trimmedNonEmpty != person.lawFirm.trimmedNonEmpty
            || normalizedAliases != person.aliases
    }

    private func commitEditsIfDirty(forPersonID personID: UUID) {
        guard editingPersonID == personID,
              let existing = store.person(id: personID),
              isEditorDirty(for: existing)
        else { return }
        saveEdits(for: existing)
    }

    private func saveEdits(for person: Person) {
        let aliases = parsedAliases(from: editAliasesText)
        store.updatePerson(
            id: person.id,
            name: editName,
            kind: editKind,
            phone: editPhone.trimmedNonEmpty,
            note: editNote.trimmedNonEmpty,
            lawFirm: editLawFirm.trimmedNonEmpty,
            aliases: aliases
        )
        if editingPersonID == person.id, let saved = store.person(id: person.id) {
            editName = saved.name
            editKind = saved.kind
            editPhone = saved.phone ?? ""
            editNote = saved.note ?? ""
            editLawFirm = saved.lawFirm ?? ""
            editAliasesText = saved.aliases.joined(separator: "、")
        }
    }

    private func loadEditor(for personID: UUID?) {
        guard let personID, let person = store.person(id: personID) else {
            editingPersonID = nil
            return
        }
        editingPersonID = person.id
        editName = person.name
        editKind = person.kind
        editPhone = person.phone ?? ""
        editNote = person.note ?? ""
        editLawFirm = person.lawFirm ?? ""
        editAliasesText = person.aliases.joined(separator: "、")
        newRelationTargetID = nil
        newRelationNote = ""
        relationError = nil
    }
}

private func personKindTint(_ kind: PersonKind) -> Color {
    switch kind {
    case .natural: return .blue
    case .legalEntity: return .indigo
    case .otherOrganization: return .purple
    case .lawyer: return .teal
    case .internalContact: return .orange
    }
}

/// 自持有等值比较与悬停态的人员列表行。
private struct PersonListRow: View, Equatable {
    let person: Person
    let isSelected: Bool
    let caseCount: Int
    let conflictCount: Int
    let softHintCount: Int
    let onSelect: () -> Void

    @State private var isHovered = false

    static func == (lhs: PersonListRow, rhs: PersonListRow) -> Bool {
        lhs.person == rhs.person
            && lhs.isSelected == rhs.isSelected
            && lhs.caseCount == rhs.caseCount
            && lhs.conflictCount == rhs.conflictCount
            && lhs.softHintCount == rhs.softHintCount
    }

    var body: some View {
        let tint = personKindTint(person.kind)
        HStack(spacing: 9) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tint.opacity(isSelected ? 0.22 : 0.12))
                    .frame(width: 26, height: 26)
                Image(systemName: person.kind.systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 1.5) {
                Text(person.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitleText)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if caseCount > 0 {
                Text("\(caseCount) 案")
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            if conflictCount > 0 {
                Text("冲突")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.red, in: Capsule())
                    .fixedSize()
                    .help("涉及 \(conflictCount) 项利害冲突")
            } else if softHintCount > 0 {
                Text("提示")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(Color.orange.opacity(0.15), in: Capsule())
                    .fixedSize()
                    .help("涉及 \(softHintCount) 条代理律师关联提示")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.15))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 1)
                    }
            } else if isHovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.055))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
    }

    private var subtitleText: String {
        if let firm = person.lawFirm.trimmedNonEmpty {
            return "\(person.kind.label) · \(firm)"
        }
        return person.kind.label
    }
}

/// 人员详情页中的单条人员关系行：带悬停高亮与悬停删除按钮。
private struct PersonRelationRow: View {
    let label: String
    let otherName: String
    let otherKind: PersonKind?
    let note: String?
    let onOpen: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6.5)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .fixedSize()

            Button(action: onOpen) {
                HStack(spacing: 5) {
                    if let otherKind {
                        Image(systemName: otherKind.systemImage)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(personKindTint(otherKind))
                    }
                    Text(otherName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)
            .help("跳转到「\(otherName)」")

            if let note = note.trimmedNonEmpty {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button(action: onDelete) {
                Image(systemName: "trash")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
            .help("删除该关系")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            Color.primary.opacity(isHovered ? 0.065 : 0.035),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
    }
}

/// 人员详情页右侧「关联案件」卡片内的富信息案件行。
private struct PersonCaseRow: View {
    let project: Project
    let subtitle: String?
    let primaryRoleLabel: String?
    let primaryRoleTint: Color
    let secondaryLabel: String?
    let onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(project.displayColor)
                .frame(width: 3.5, height: subtitle == nil ? 20 : 32)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(project.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(project.isArchived ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if project.caseStatus == .monitoring {
                        Text("履行中")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.teal)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.teal.opacity(0.14), in: Capsule())
                            .fixedSize()
                    } else if project.isArchived {
                        Text("已归档")
                            .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .fixedSize()
                    }
                }

                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 5) {
                if let primaryRoleLabel {
                    Text(primaryRoleLabel)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(primaryRoleTint)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(primaryRoleTint.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                if let secondaryLabel {
                    Text(secondaryLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isHovered ? .secondary : .tertiary)
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(
            Color.primary.opacity(isHovered ? 0.065 : 0.035),
            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(
                    isHovered ? project.displayColor.opacity(0.32) : Color.primary.opacity(0.06),
                    lineWidth: 1
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { isHovered = $0 }
    }
}
