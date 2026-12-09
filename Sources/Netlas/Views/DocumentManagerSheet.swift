import SwiftUI
import UniformTypeIdentifiers

/// 单节点完整卷宗管理弹窗：分类筛选、拖放、Quick Look、重新定位与原地引用说明。
struct DocumentManagerSheet: View {
    @ObservedObject var store: AppStore
    let nodeID: UUID

    @Environment(\.dismiss) private var dismiss

    @State private var searchText = ""
    @State private var selectedCategory: DocumentCategory?
    @State private var isDropTargeted = false
    @State private var moveIntoCaseFolder = false

    private var node: Node? {
        store.node(with: nodeID)
    }

    private var project: Project? {
        guard let node else { return nil }
        return store.project(with: node.projectID)
    }

    private var boundFolder: URL? {
        DocumentStoreService.resolveFolder(
            path: project?.folderPath,
            bookmarkData: project?.folderBookmarkData
        )
    }

    private var attachments: [DocumentAttachment] {
        node?.attachments ?? []
    }

    private var filteredAttachments: [DocumentAttachment] {
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return attachments.filter { attachment in
            if let selectedCategory, attachment.category != selectedCategory { return false }
            guard !needle.isEmpty else { return true }
            return attachment.displayName.lowercased().contains(needle)
                || attachment.originalFileName.lowercased().contains(needle)
                || (attachment.note?.lowercased().contains(needle) ?? false)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            filterBar
            if boundFolder != nil {
                Divider()
                moveToggleBar
            }
            Divider()
            documentList
            Divider()
            footer
        }
        .frame(width: 680, height: 520)
        .background(WarmCanvasBackground())
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(node?.title ?? "节点卷宗")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)

                HStack(spacing: 7) {
                    if let project {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(project.displayColor)
                                .frame(width: 7, height: 7)
                            Text(project.name)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }

                    Text("\(attachments.count) 份文档")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Button {
                addPickedFiles()
            } label: {
                Label("添加文件/文件夹", systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - Filters

    private var filterBar: some View {
        VStack(spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                TextField("筛选文档名称或备注…", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
            .overlay {
                RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(Color.secondary.opacity(0.18), lineWidth: 1)
            }

            HStack(spacing: 6) {
                categoryPill(title: "全部", count: attachments.count, category: nil)
                ForEach(DocumentCategory.allCases) { category in
                    let count = attachments.filter { $0.category == category }.count
                    categoryPill(
                        title: store.vocabulary.documentLabel(for: category),
                        count: count,
                        category: category
                    )
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private func categoryPill(title: String, count: Int, category: DocumentCategory?) -> some View {
        let isSelected = selectedCategory == category
        let tint = category?.color ?? Color.accentColor

        return Button {
            selectedCategory = category
        } label: {
            HStack(spacing: 4) {
                if let category {
                    Image(systemName: category.systemImage)
                        .font(.system(size: 9.5, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                Text("\(count)")
                    .font(.system(size: 9.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? tint : Color.secondary)
            }
            .foregroundStyle(isSelected ? tint : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                (isSelected ? tint.opacity(0.14) : Color.primary.opacity(0.045)),
                in: Capsule()
            )
            .overlay {
                Capsule().strokeBorder(
                    isSelected ? tint.opacity(0.35) : Color.secondary.opacity(0.12),
                    lineWidth: 0.75
                )
            }
        }
        .buttonStyle(.plain)
    }

    private var moveToggleBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            Toggle("拖入零散文件时自动移入\(store.vocabulary.projectNoun)卷宗目录", isOn: $moveIntoCaseFolder)
                .toggleStyle(.checkbox)
                .font(.system(size: 11.5))
            Spacer()
            if let boundFolder {
                Text(boundFolder.lastPathComponent)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: - List

    private var documentList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if filteredAttachments.isEmpty {
                    emptyState
                } else {
                    ForEach(filteredAttachments) { attachment in
                        attachmentRow(attachment)
                        Divider()
                            .padding(.leading, 44)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.055) : Color.clear)
                .padding(8)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    Color.accentColor.opacity(isDropTargeted ? 0.75 : 0),
                    style: StrokeStyle(lineWidth: 1.5, dash: [7, 5])
                )
                .padding(8)
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "paperclip")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(.tertiary)
            Text(attachments.isEmpty ? "尚未关联任何文档" : "没有符合筛选条件的文档")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("将文件或文件夹拖到此区域，或点击右上角添加。默认原地引用，不复制原件。")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
    }

    private func attachmentRow(_ attachment: DocumentAttachment) -> some View {
        let resolution = DocumentStoreService.resolve(attachment)
        let resolvedURL: URL? = {
            switch resolution {
            case .available(let url), .stale(let url, _): return url
            case .missing: return nil
            }
        }()
        let isMissing: Bool = {
            if case .missing = resolution { return true }
            return false
        }()

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: attachment.isDirectory ? "folder.fill" : attachment.category.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(attachment.category.color)
                .frame(width: 24, height: 24)
                .background(attachment.category.color.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    TextField("文档名称", text: displayNameBinding(attachment))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)

                    categoryMenu(attachment)

                    if isMissing {
                        Text("已失联")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.13), in: Capsule())

                        Button("重新定位") {
                            relocate(attachment)
                        }
                        .font(.system(size: 10, weight: .medium))
                        .buttonStyle(.plain)
                        .foregroundStyle(.orange)
                    } else if attachment.isDirectory {
                        Text("文件夹")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.secondary.opacity(0.10), in: Capsule())
                    }
                }

                TextField("添加备注（可选）", text: noteBinding(attachment))
                    .textFieldStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                Button {
                    if let resolvedURL {
                        QuickLookCoordinator.shared.preview(urls: [resolvedURL])
                    }
                } label: {
                    Image(systemName: "eye")
                }
                .disabled(resolvedURL == nil)
                .help("Quick Look 预览")

                Button {
                    if let resolvedURL { DocumentStoreService.open(resolvedURL) }
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                }
                .disabled(resolvedURL == nil)
                .help("打开文件")

                Button {
                    if let resolvedURL { DocumentStoreService.revealInFinder(resolvedURL) }
                } label: {
                    Image(systemName: "folder")
                }
                .disabled(resolvedURL == nil)
                .help("在 Finder 中显示")

                Button {
                    store.deleteAttachment(nodeID: nodeID, attachmentID: attachment.id)
                } label: {
                    Image(systemName: "trash")
                }
                .help("移除关联（不删除原件）")
            }
            .buttonStyle(.plain)
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            if let resolvedURL { DocumentStoreService.open(resolvedURL) }
        }
    }

    private func categoryMenu(_ attachment: DocumentAttachment) -> some View {
        Menu {
            ForEach(DocumentCategory.allCases) { category in
                Button {
                    var updated = attachment
                    updated.category = category
                    store.updateAttachment(nodeID: nodeID, attachment: updated)
                } label: {
                    Label(store.vocabulary.documentLabel(for: category), systemImage: category.systemImage)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: attachment.category.systemImage)
                    .font(.system(size: 8.5))
                Text(store.vocabulary.documentLabel(for: attachment.category))
                    .font(.system(size: 9.5, weight: .medium))
            }
            .foregroundStyle(attachment.category.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(attachment.category.color.opacity(0.10), in: Capsule())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: "link")
                .font(.system(size: 10))
            Text("默认原地引用，改名或移动不断链；移除仅解除关联，不删除原件。")
                .font(.system(size: 10.5))
            Spacer()
            Button("完成") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - Actions

    private func addPickedFiles() {
        let urls = DocumentStoreService.pickFilesAndFolders()
        guard !urls.isEmpty else { return }
        store.addAttachments(
            to: nodeID,
            urls: urls,
            moveIntoCaseFolder: moveIntoCaseFolder && boundFolder != nil
        )
    }

    private func relocate(_ attachment: DocumentAttachment) {
        guard let url = DocumentStoreService.pickReplacementFile(isDirectory: attachment.isDirectory) else {
            return
        }
        store.relocateAttachment(nodeID: nodeID, attachmentID: attachment.id, newURL: url)
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url: URL?
                if let data = item as? Data {
                    url = URL(dataRepresentation: data, relativeTo: nil)
                } else if let directURL = item as? URL {
                    url = directURL
                } else if let nsURL = item as? NSURL {
                    url = nsURL as URL
                } else {
                    url = nil
                }
                guard let url else { return }
                DispatchQueue.main.async {
                    store.addAttachments(
                        to: nodeID,
                        urls: [url],
                        moveIntoCaseFolder: moveIntoCaseFolder && boundFolder != nil
                    )
                }
            }
        }
        return true
    }

    // MARK: - Bindings

    private func currentAttachment(_ attachment: DocumentAttachment) -> DocumentAttachment {
        store.node(with: nodeID)?.attachments.first { $0.id == attachment.id } ?? attachment
    }

    private func displayNameBinding(_ attachment: DocumentAttachment) -> Binding<String> {
        Binding(
            get: { currentAttachment(attachment).displayName },
            set: { newValue in
                var updated = currentAttachment(attachment)
                updated.displayName = newValue
                store.updateAttachment(nodeID: nodeID, attachment: updated)
            }
        )
    }

    private func noteBinding(_ attachment: DocumentAttachment) -> Binding<String> {
        Binding(
            get: { currentAttachment(attachment).note ?? "" },
            set: { newValue in
                var updated = currentAttachment(attachment)
                updated.note = newValue.isEmpty ? nil : newValue
                store.updateAttachment(nodeID: nodeID, attachment: updated)
            }
        )
    }
}
