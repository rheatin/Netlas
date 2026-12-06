import AppKit
import Foundation
import QuickLookUI
import UniformTypeIdentifiers

/// macOS 文件、文件夹与 Quick Look 的唯一副作用边界。
/// Bookmark 创建/解析保持 nonisolated，便于 CLI 自检直接调用；面板与预览面板统一在 MainActor。
enum DocumentStoreService {
    // MARK: - Bookmark helpers (nonisolated, CLI-testable)

    static func makeAttachment(
        from url: URL,
        category: DocumentCategory = .other,
        note: String? = nil
    ) -> DocumentAttachment {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
        let bookmark = try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        return DocumentAttachment(
            displayName: url.lastPathComponent,
            originalFileName: url.lastPathComponent,
            lastKnownPath: url.path,
            bookmarkData: bookmark,
            isDirectory: isDirectory,
            category: category,
            note: note
        )
    }

    static func resolve(_ attachment: DocumentAttachment) -> ResolvedDocumentState {
        if let data = attachment.bookmarkData {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ) {
                if FileManager.default.fileExists(atPath: url.path) {
                    if isStale {
                        return .stale(url, refreshedBookmark: refreshedBookmark(for: url))
                    }
                    return .available(url)
                }
            }
        }

        if FileManager.default.fileExists(atPath: attachment.lastKnownPath) {
            let url = URL(fileURLWithPath: attachment.lastKnownPath)
            return .stale(url, refreshedBookmark: refreshedBookmark(for: url))
        }

        return .missing(lastKnownPath: attachment.lastKnownPath)
    }

    static func makeFolderBookmark(for url: URL) -> (path: String, bookmarkData: Data?) {
        (url.path, refreshedBookmark(for: url))
    }

    static func resolveFolder(path: String?, bookmarkData: Data?) -> URL? {
        if let data = bookmarkData {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: data,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        if let path, FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    static func copyOrMoveIntoCaseFolder(
        sourceURL: URL,
        caseFolderURL: URL,
        nodeTitle: String,
        move: Bool
    ) throws -> URL {
        let fileManager = FileManager.default
        let safeNodeTitle = sanitizedFolderName(nodeTitle)
        let destinationFolder = caseFolderURL.appendingPathComponent(safeNodeTitle, isDirectory: true)
        try fileManager.createDirectory(at: destinationFolder, withIntermediateDirectories: true)

        let sourceStandardized = sourceURL.standardizedFileURL
        if sourceStandardized.deletingLastPathComponent() == destinationFolder.standardizedFileURL {
            return sourceStandardized
        }

        let destinationURL = uniqueDestination(
            in: destinationFolder,
            fileName: sourceURL.lastPathComponent,
            fileManager: fileManager
        )

        if move {
            try fileManager.moveItem(at: sourceURL, to: destinationURL)
        } else {
            try fileManager.copyItem(at: sourceURL, to: destinationURL)
        }
        return destinationURL
    }

    // MARK: - AppKit UI helpers

    @MainActor
    static func pickFilesAndFolders() -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "添加"
        panel.message = "选择要原地引用的文件或文件夹"
        return panel.runModal() == .OK ? panel.urls : []
    }

    @MainActor
    static func pickSingleFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "绑定"
        panel.message = "选择案件卷宗文件夹"
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func pickReplacementFile(isDirectory: Bool) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !isDirectory
        panel.canChooseDirectories = isDirectory
        panel.allowsMultipleSelection = false
        panel.prompt = "重新定位"
        panel.message = isDirectory ? "选择文档所在的新文件夹" : "选择文档的新位置"
        return panel.runModal() == .OK ? panel.url : nil
    }

    @MainActor
    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    @MainActor
    static func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: - Private

    private static func refreshedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(
            options: .minimalBookmark,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private static func sanitizedFolderName(_ raw: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>")
            .union(.newlines)
            .union(.controlCharacters)
        let cleaned = raw.components(separatedBy: invalid)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "未命名事项" : cleaned
    }

    private static func uniqueDestination(
        in folder: URL,
        fileName: String,
        fileManager: FileManager
    ) -> URL {
        let original = folder.appendingPathComponent(fileName)
        guard fileManager.fileExists(atPath: original.path) else { return original }

        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        var index = 2
        while true {
            let candidateName = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let candidate = folder.appendingPathComponent(candidateName)
            if !fileManager.fileExists(atPath: candidate.path) {
                return candidate
            }
            index += 1
        }
    }
}

/// Quick Look 预览面板协调器。全应用共享一个数据源，避免面板持有失效数组。
@MainActor
final class QuickLookCoordinator: NSObject,
    @preconcurrency QLPreviewPanelDataSource,
    QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    private var previewURLs: [URL] = []

    func preview(urls: [URL], initialIndex: Int = 0) {
        guard !urls.isEmpty else { return }
        previewURLs = urls

        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = self
        panel.delegate = self
        panel.currentPreviewItemIndex = min(max(0, initialIndex), urls.count - 1)
        panel.reloadData()
        if !panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        previewURLs.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        guard previewURLs.indices.contains(index) else { return nil }
        return previewURLs[index] as NSURL
    }
}
