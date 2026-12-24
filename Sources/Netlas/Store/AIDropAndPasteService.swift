import AppKit
import Foundation
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

extension AppStore {
    /// 全应用支持拖入 AI 识别的内容类型：文件、PDF、截图图片以及直接拖入的纯文本片段。
    static let aiAcceptedDropTypes: [UTType] = [
        .fileURL,
        .pdf,
        .png,
        .jpeg,
        .tiff,
        .image,
        .utf8PlainText,
        .plainText,
        .text,
    ]

    /// 过滤拖入或直输的纯文本，避免把空白、裸 `file://` 路径或侧栏已有案件的 UUID 拖拽误当作 AI 识别文本。
    nonisolated static func sanitizedDraggedTextForAI(
        _ rawText: String,
        existingProjectIDs: Set<UUID>
    ) -> String? {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("file://") {
            return nil
        }
        if let uuid = UUID(uuidString: trimmed), existingProjectIDs.contains(uuid) {
            return nil
        }
        return trimmed
    }

    /// 快速输入栏直接提交文本，立即打开浮动 AI 助手并触发识别流水线。
    @MainActor
    @discardableResult
    func ingestDirectText(_ rawText: String, lockingProjectID: UUID? = nil) -> Bool {
        let existingProjectIDs = Set(data.projects.map(\.id))
        guard let cleaned = Self.sanitizedDraggedTextForAI(rawText, existingProjectIDs: existingProjectIDs) else {
            return false
        }
        let effectiveLock = lockingProjectID ?? aiController.lockedProjectID
        openAIWorkbench(lockingProjectID: effectiveLock)
        let timestamp = Self.captureTimestampString()
        Task { @MainActor [weak self] in
            guard let self else { return }
            await self.aiController.ingestPastedText(
                cleaned,
                suggestedName: "快速输入文本-\(timestamp).txt",
                lockedProjectID: effectiveLock
            )
        }
        return true
    }

    /// 读取系统剪贴板中的文件、截图或文本并立即交由 AI 识别。
    @MainActor
    func ingestPasteboardWithAI(lockingProjectID: UUID? = nil) {
        let pasteboard = NSPasteboard.general
        let effectiveLock = lockingProjectID ?? aiController.lockedProjectID

        if let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            ingestDroppedURLsWithAI(fileURLs, lockingProjectID: effectiveLock)
            return
        }

        if let pngData = Self.extractPasteboardPNGData(from: pasteboard) {
            openAIWorkbench(lockingProjectID: effectiveLock)
            let timestamp = Self.captureTimestampString()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.aiController.ingestImageData(
                    pngData,
                    suggestedName: "剪贴板截图-\(timestamp).png",
                    lockedProjectID: effectiveLock
                )
            }
            return
        }

        if let text = pasteboard.string(forType: .string)?.trimmedNonEmpty {
            openAIWorkbench(lockingProjectID: effectiveLock)
            let timestamp = Self.captureTimestampString()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.aiController.ingestPastedText(
                    text,
                    suggestedName: "粘贴文本-\(timestamp).txt",
                    lockedProjectID: effectiveLock
                )
            }
            return
        }

        openAIWorkbench(lockingProjectID: effectiveLock)
        showFeedback(
            icon: "doc.on.clipboard",
            tint: .orange,
            message: "剪贴板中暂无可识别的文件、截图或文本",
            canUndo: false,
            duration: 3.0
        )
    }

    /// 全应用环境拖放入口：按 fileURL → 图片 → 纯文本 严格优先级解析，松手即打开浮动 AI 助手并自动开始识别。
    @MainActor
    func handleAIDrop(providers: [NSItemProvider], lockingProjectID: UUID? = nil) -> Bool {
        let supportedTypes = Self.aiAcceptedDropTypes
        let matching = providers.filter { provider in
            supportedTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
        }
        guard !matching.isEmpty else { return false }

        let effectiveLock = lockingProjectID
        let existingProjectIDs = Set(data.projects.map(\.id))
        let timestamp = Self.captureTimestampString()

        Self.loadDroppedPayloads(
            from: matching,
            existingProjectIDs: existingProjectIDs,
            timestamp: timestamp
        ) { [weak self] urls, images, texts in
            guard let self else { return }
            guard !urls.isEmpty || !images.isEmpty || !texts.isEmpty else { return }
            self.openAIWorkbench(lockingProjectID: effectiveLock)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !urls.isEmpty {
                    await self.aiController.ingestFiles(urls: urls, lockedProjectID: effectiveLock)
                }
                for image in images {
                    await self.aiController.ingestImageData(
                        image.data,
                        suggestedName: image.name,
                        lockedProjectID: effectiveLock
                    )
                }
                for item in texts {
                    await self.aiController.ingestPastedText(
                        item.text,
                        suggestedName: item.name,
                        lockedProjectID: effectiveLock
                    )
                }
            }
        }
        return true
    }

    /// 在 nonisolated 上下文中注册 NSItemProvider 后台 XPC 回调，确保不会隐式继承 @MainActor 隔离检查而触发队列断言闪退。
    nonisolated private static func loadDroppedPayloads(
        from providers: [NSItemProvider],
        existingProjectIDs: Set<UUID>,
        timestamp: String,
        onComplete: @escaping @MainActor ([URL], [(data: Data, name: String)], [(text: String, name: String)]) -> Void
    ) {
        let collector = AIDropPayloadCollector()
        let group = DispatchGroup()

        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data, _ in
                    if let data,
                       let pathString = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
                       let url = URL(string: pathString),
                       url.isFileURL {
                        collector.appendURL(url)
                    }
                    group.leave()
                }
            } else if let imageType = [UTType.png, .jpeg, .tiff, .image].first(where: {
                provider.hasItemConformingToTypeIdentifier($0.identifier)
            }) {
                let suggested = provider.suggestedName?.trimmedNonEmpty ?? "拖入截图-\(timestamp)"
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: imageType.identifier) { data, _ in
                    if let data, let pngData = AppStore.convertImageDataToPNG(data) {
                        collector.appendImage(pngData, name: "\(suggested).png")
                    }
                    group.leave()
                }
            } else if let textType = [UTType.utf8PlainText, .plainText, .text].first(where: {
                provider.hasItemConformingToTypeIdentifier($0.identifier)
            }) {
                let suggested = provider.suggestedName?.trimmedNonEmpty ?? "拖入文本-\(timestamp)"
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: textType.identifier) { data, _ in
                    if let data,
                       let decoded = AppStore.decodeDroppedText(from: data),
                       let cleaned = AppStore.sanitizedDraggedTextForAI(
                           decoded,
                           existingProjectIDs: existingProjectIDs
                       ) {
                        let fileName = suggested.hasSuffix(".txt") ? suggested : "\(suggested).txt"
                        collector.appendText(cleaned, name: fileName)
                    }
                    group.leave()
                }
            }
        }

        group.notify(queue: .main) {
            let (urls, images, texts) = collector.snapshot()
            Task { @MainActor in
                onComplete(urls, images, texts)
            }
        }
    }

    private static func extractPasteboardPNGData(from pasteboard: NSPasteboard) -> Data? {
        if let png = pasteboard.data(forType: .png), !png.isEmpty {
            return png
        }
        if let tiff = pasteboard.data(forType: .tiff), !tiff.isEmpty {
            return convertImageDataToPNG(tiff)
        }
        if let image = NSImage(pasteboard: pasteboard),
           let tiff = image.tiffRepresentation {
            return convertImageDataToPNG(tiff)
        }
        return nil
    }

    nonisolated private static func convertImageDataToPNG(_ rawData: Data) -> Data? {
        if rawData.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return rawData
        }
        guard let rep = NSBitmapImageRep(data: rawData) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    nonisolated private static func decodeDroppedText(from data: Data) -> String? {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf16 = String(data: data, encoding: .utf16) {
            return utf16
        }
        return nil
    }

    private static func captureTimestampString() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HHmmss"
        return formatter.string(from: Date())
    }
}

private final class AIDropPayloadCollector: Sendable {
    private struct State: Sendable {
        var urls: [URL] = []
        var images: [(data: Data, name: String)] = []
        var texts: [(text: String, name: String)] = []
    }

    private let state = Mutex<State>(State())

    func appendURL(_ url: URL) {
        state.withLock { $0.urls.append(url) }
    }

    func appendImage(_ data: Data, name: String) {
        state.withLock { $0.images.append((data, name)) }
    }

    func appendText(_ text: String, name: String) {
        state.withLock { $0.texts.append((text, name)) }
    }

    func snapshot() -> ([URL], [(data: Data, name: String)], [(text: String, name: String)]) {
        state.withLock { ($0.urls, $0.images, $0.texts) }
    }
}
