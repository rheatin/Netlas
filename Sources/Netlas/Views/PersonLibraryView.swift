import SwiftUI

/// 人员库：全局人员列表 + 人员详情（基本信息 / 参与案件 / 人员关系）。
/// 诉讼地位与归属属于「案件对人员的引用」，不在人员本体上；同一人可在不同案件有不同地位。
struct PersonLibraryView: View {
    let store: AppStore

    @State private var searchText = ""
    @State private var editName = ""
    @State private var editKind: PersonKind = .natural
    @State private var editPhone = ""
    @State private var editNote = ""
    @State private var newRelationTargetID: UUID?
    @State private var newRelationType: PersonRelationType = .agency
    @State private var newRelationNote = ""
    @State private var relationError: String?
    @State private var showDeleteConfirm = false

    private var filteredPersons: [Person] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return store.data.persons }
        return store.data.persons.filter { $0.name.localizedCaseInsensitiveContains(query) }
    }

    private var selectedPerson: Person? {
        store.selectedPersonID.flatMap { store.person(id: $0) }
    }

    var body: some View {
        HStack(spacing: 0) {
            listPane
                .frame(width: 264)
            Divider()
            detailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onChange(of: store.selectedPersonID, initial: true) { _, _ in loadEditor() }
    }

    // MARK: - 列表

    private var listPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索人员", text: $searchText)
                    .textFieldStyle(.plain)
                Spacer(minLength: 0)
                Button {
                    let person = store.addPerson(name: "新人员", kind: .natural)
                    store.selectedPersonID = person.id
                } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(.plain)
                .help("新建人员")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Divider()

            if filteredPersons.isEmpty {
                Text(store.data.persons.isEmpty ? "人员库为空，点右上角 + 新建" : "未找到匹配的人员")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(16)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(filteredPersons) { person in
                            personRow(person)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    private func personRow(_ person: Person) -> some View {
        let isSelected = store.selectedPersonID == person.id
        return HStack(spacing: 9) {
            Image(systemName: person.kind == .natural ? "person.fill" : "building.2.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 20, alignment: .center)
            VStack(alignment: .leading, spacing: 1) {
                Text(person.name)
                    .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                    .lineLimit(1)
                Text(person.kind.label)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            let count = store.caseCount(forPerson: person.id)
            if count > 0 {
                Text("\(count) 案")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture { store.selectedPersonID = person.id }
    }

    // MARK: - 详情

    @ViewBuilder
    private var detailPane: some View {
        if let person = selectedPerson {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    infoSection(person)
                    casesSection(person)
                    relationsSection(person)
                    dangerSection(person)
                }
                .padding(20)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "person.2")
                    .font(.system(size: 30))
                    .foregroundStyle(.tertiary)
                Text("从左侧选择人员查看详情")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.secondary)
    }

    private func infoSection(_ person: Person) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("基本信息")
            HStack(spacing: 10) {
                TextField("姓名", text: $editName)
                    .frame(maxWidth: 240)
                Picker("类型", selection: $editKind) {
                    ForEach(PersonKind.allCases) { kind in
                        Text(kind.label).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 130)
            }
            HStack(spacing: 10) {
                TextField("联系电话", text: $editPhone)
                    .frame(maxWidth: 240)
                TextField("备注", text: $editNote)
            }
            Button("保存信息") {
                var updated = person
                let name = editName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty { updated.name = name }
                updated.kind = editKind
                updated.phone = editPhone.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                updated.note = editNote.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                store.updatePerson(updated)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
    }

    private func casesSection(_ person: Person) -> some View {
        let participations = store.participations(forPerson: person.id)
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("参与案件（\(participations.count)）")
            if participations.isEmpty {
                Text("尚未作为当事人加入任何案件")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(participations, id: \.project.id) { entry in
                    HStack(spacing: 8) {
                        Circle()
                            .fill(entry.project.displayColor)
                            .frame(width: 8, height: 8)
                        Text(entry.project.name)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                        if let role = entry.reference.role {
                            Text(role.label)
                                .font(.system(size: 10, weight: .semibold, design: .rounded))
                                .foregroundStyle(chipColor(side: entry.reference.side, project: entry.project))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(chipColor(side: entry.reference.side, project: entry.project).opacity(0.14), in: Capsule())
                        }
                        if let side = entry.reference.side {
                            Text(side.label)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture {
                        store.focusedProjectID = entry.project.id
                        store.selectedProjectID = entry.project.id
                        store.requestedView = .list
                    }
                }
            }
        }
    }

    private func chipColor(side: PartySide?, project: Project) -> Color {
        switch side {
        case .ours: return project.displayColor
        case .opposing: return .red
        case .other, nil: return .secondary
        }
    }

    private func relationsSection(_ person: Person) -> some View {
        let relations = store.relations(forPerson: person.id)
        let targets = store.data.persons.filter { $0.id != person.id }
        return VStack(alignment: .leading, spacing: 8) {
            sectionTitle("人员关系（\(relations.count)）")
            if relations.isEmpty {
                Text("暂无关系")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            } else {
                ForEach(relations) { relation in
                    relationRow(person: person, relation: relation)
                }
            }
            if !targets.isEmpty {
                HStack(spacing: 8) {
                    Picker("关系对象", selection: $newRelationTargetID) {
                        Text("选择人员").tag(nil as UUID?)
                        ForEach(targets) { target in
                            Text(target.name).tag(Optional(target.id))
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                    Picker("关系类型", selection: $newRelationType) {
                        ForEach(PersonRelationType.allCases) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    .labelsHidden()
                    .frame(maxWidth: 130)
                    TextField("备注（可选）", text: $newRelationNote)
                    Button("添加关系") {
                        guard let targetID = newRelationTargetID else { return }
                        let added = store.addRelation(
                            fromId: person.id,
                            toId: targetID,
                            type: newRelationType,
                            note: newRelationNote.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                        )
                        if added == nil {
                            relationError = "该人员关系已存在"
                        } else {
                            relationError = nil
                            newRelationNote = ""
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(newRelationTargetID == nil)
                    .onChange(of: newRelationTargetID) { _, _ in
                        relationError = nil
                    }
                }
                if let relationError {
                    Text(relationError)
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                }
            }
        }
    }

    private func relationRow(person: Person, relation: PersonRelation) -> some View {
        let isOutgoing = relation.fromId == person.id
        let otherID = isOutgoing ? relation.toId : relation.fromId
        let otherName = store.person(id: otherID)?.name ?? "（已删除）"
        let label = isOutgoing ? relation.type.outgoingLabel : relation.type.incomingLabel
        return HStack(spacing: 8) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
            Button {
                store.openPerson(otherID)
            } label: {
                Text(otherName)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .help("跳转到「\(otherName)」")
            if let note = relation.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                store.deleteRelation(id: relation.id)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("删除该关系")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func dangerSection(_ person: Person) -> some View {
        let participations = store.participations(forPerson: person.id)
        return VStack(alignment: .leading, spacing: 8) {
            Divider()
            Button("删除人员", role: .destructive) {
                showDeleteConfirm = true
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .confirmationDialog(
                "删除人员「\(person.name)」？",
                isPresented: $showDeleteConfirm,
                titleVisibility: .visible
            ) {
                Button("删除并移除引用", role: .destructive) {
                    store.deletePerson(id: person.id)
                    store.selectedPersonID = nil
                }
                Button("取消", role: .cancel) {}
            } message: {
                if participations.isEmpty {
                    Text("该人员未被任何案件引用，删除后同时移除涉及他的人员关系。")
                } else {
                    Text("该人员是 \(participations.count) 个案件的当事人：\(participations.map { $0.project.name }.joined(separator: "、"))。删除后这些案件中的当事人引用与涉及他的人员关系将一并移除。")
                }
            }
        }
    }

    private func loadEditor() {
        guard let person = selectedPerson else { return }
        editName = person.name
        editKind = person.kind
        editPhone = person.phone ?? ""
        editNote = person.note ?? ""
        newRelationTargetID = nil
        newRelationNote = ""
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
