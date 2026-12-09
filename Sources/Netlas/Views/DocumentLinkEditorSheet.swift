import SwiftUI

/// 文档外链编辑弹窗：名称 + URL。URL 非法时保存禁用并给出红字说明；
/// 存储层（AppStore.addDocumentLink / updateDocumentLink）会再校验一次兜底。
struct DocumentLinkEditorSheet: View {
    @ObservedObject var store: AppStore
    let nodeID: UUID
    /// nil 表示新建，非 nil 表示编辑已有链接。
    let link: DocumentLink?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var note: String
    @State private var urlString: String

    init(store: AppStore, nodeID: UUID, link: DocumentLink?) {
        self.store = store
        self.nodeID = nodeID
        self.link = link
        _name = State(initialValue: link?.name ?? "")
        _note = State(initialValue: link?.note ?? "")
        _urlString = State(initialValue: link?.urlString ?? "")
    }

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedURL: String {
        urlString.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var urlIsValid: Bool { DocumentLink.isValid(trimmedURL) }

    private var canSave: Bool { !trimmedName.isEmpty && urlIsValid }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(link == nil ? "添加文档链接" : "编辑文档链接")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            Form {
                Section("链接信息") {
                    TextField("名称", text: $name, prompt: Text("例：证据目录（WPS）"))
                    TextField("链接地址", text: $urlString, prompt: Text("https://www.kdocs.cn/l/…"))
                    TextField("备注", text: $note, prompt: Text("可选：如「庭审质证版本」"))
                    if !trimmedURL.isEmpty && !urlIsValid {
                        Text("链接无效：需以 http:// 或 https:// 开头并包含主机名。")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else {
                        Text("粘贴 WPS 金山文档等云文档的分享链接，点击链接会用默认浏览器打开。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .formStyle(.grouped)

            Divider()

            HStack {
                Spacer()
                Button("取消") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button(link == nil ? "添加" : "保存") {
                    save()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func save() {
        let succeeded: Bool
        if var existing = link {
            existing.name = trimmedName
            existing.note = note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? nil
                : note.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.urlString = trimmedURL
            succeeded = store.updateDocumentLink(nodeID: nodeID, link: existing)
        } else {
            succeeded = store.addDocumentLink(
                nodeID: nodeID,
                name: trimmedName,
                note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                urlString: trimmedURL
            )
        }
        if succeeded {
            dismiss()
        }
    }
}
