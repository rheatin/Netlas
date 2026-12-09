import AppKit
import SwiftUI

/// 文档外链编辑弹窗：名称 + URL。URL 非法时保存禁用并给出红字说明；
/// 存储层（AppStore.addDocumentLink / updateDocumentLink）会再校验一次兜底。
struct DocumentLinkEditorSheet: View {
    let store: AppStore
    let nodeID: UUID
    /// nil 表示新建，非 nil 表示编辑已有链接。
    let link: DocumentLink?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var note: String
    @State private var urlString: String
    @State private var didAutoExtract = false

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
                        .onChange(of: urlString) { _, newValue in
                            applySmartExtraction(from: newValue, overwriteNameIfEmpty: true)
                        }
                    Button("从剪贴板智能粘贴") {
                        guard let clipboard = NSPasteboard.general.string(forType: .string) else { return }
                        applySmartExtraction(
                            from: clipboard,
                            overwriteNameIfEmpty: true,
                            force: true
                        )
                    }
                    .buttonStyle(.link)
                    TextField("备注", text: $note, prompt: Text("可选：如「庭审质证版本」"))
                    if !trimmedURL.isEmpty && !urlIsValid {
                        Text("链接无效：需以 http:// 或 https:// 开头并包含主机名。")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if didAutoExtract && urlIsValid {
                        Text("已自动识别分享链接与标题，可直接保存。")
                            .font(.caption)
                            .foregroundStyle(.green)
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

    /// 分享文本智能解析：URL 字段粘贴整段 WPS/飞书消息时自动清洗链接，并在名称空白时补标题。
    private func applySmartExtraction(
        from raw: String,
        overwriteNameIfEmpty: Bool,
        force: Bool = false
    ) {
        guard let extracted = DocumentLink.extractFromSharedText(raw) else { return }
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard force || trimmedRaw != extracted.urlString else { return }

        urlString = extracted.urlString
        if overwriteNameIfEmpty, trimmedName.isEmpty, let title = extracted.title {
            name = title
        }
        didAutoExtract = true
    }
}
