import AppKit
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
import Vision

// MARK: - Typed Sendable JSON Value (Tool Schemas & Wire Payloads)

/// 类型安全的跨线程 JSON 值表达，消除不安全的 `[String: Any]` 传递。
enum AIJSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([AIJSONValue])
    case object([String: AIJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let boolValue = try? container.decode(Bool.self) {
            self = .bool(boolValue)
        } else if let intValue = try? container.decode(Int.self) {
            self = .int(intValue)
        } else if let doubleValue = try? container.decode(Double.self) {
            self = .double(doubleValue)
        } else if let stringValue = try? container.decode(String.self) {
            self = .string(stringValue)
        } else if let arrayValue = try? container.decode([AIJSONValue].self) {
            self = .array(arrayValue)
        } else if let objectValue = try? container.decode([String: AIJSONValue].self) {
            self = .object(objectValue)
        } else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "无法解析的 JSON 值类型"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .int(let value):
            try container.encode(value)
        case .double(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .int(let i): return i
        case .double(let d) where d.isFinite && d.rounded() == d: return Int(d)
        case .string(let s): return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default: return nil
        }
    }

    var arrayValue: [AIJSONValue]? {
        if case .array(let arr) = self { return arr }
        return nil
    }

    var objectValue: [String: AIJSONValue]? {
        if case .object(let obj) = self { return obj }
        return nil
    }

    subscript(key: String) -> AIJSONValue? {
        guard case .object(let obj) = self else { return nil }
        return obj[key]
    }

    func compactJSONString() -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(self) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}

extension PIIRedactionMap {
    /// 递归回填 JSON 值树中的全部字符串叶子节点（保持 JSON 转义结构 100% 合法）。
    func rehydrateJSONValue(_ value: AIJSONValue) -> AIJSONValue {
        guard !isEmpty else { return value }
        switch value {
        case .null, .bool, .int, .double:
            return value
        case .string(let text):
            return .string(rehydrate(text))
        case .array(let items):
            return .array(items.map { rehydrateJSONValue($0) })
        case .object(let dict):
            var result: [String: AIJSONValue] = [:]
            result.reserveCapacity(dict.count)
            for (k, v) in dict {
                result[rehydrate(k)] = rehydrateJSONValue(v)
            }
            return .object(result)
        }
    }
}

// MARK: - Prepared Document Artifact Types

/// 单个本地 Vision OCR 识别文本区域（归一化左上角坐标系）。
struct OCRTextRegion: Codable, Equatable, Hashable, Sendable {
    var text: String
    var confidence: Float
    var topLeftBoundingBox: CGRectCodable

    init(text: String, confidence: Float = 1.0, topLeftBoundingBox: CGRectCodable) {
        self.text = text
        self.confidence = confidence
        self.topLeftBoundingBox = topLeftBoundingBox
    }
}

/// 预处理后的单页文档结构。
struct PreparedDocumentPage: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: Int { pageNumber }
    var pageNumber: Int
    var reconstructedText: String
    var ocrRegions: [OCRTextRegion]
    var detectedCaseNumbers: [String]
    var detectedDates: [String]
    var detectedAmounts: [String]
    var isHotspot: Bool

    init(
        pageNumber: Int,
        reconstructedText: String,
        ocrRegions: [OCRTextRegion] = [],
        detectedCaseNumbers: [String] = [],
        detectedDates: [String] = [],
        detectedAmounts: [String] = [],
        isHotspot: Bool = false
    ) {
        self.pageNumber = pageNumber
        self.reconstructedText = reconstructedText
        self.ocrRegions = ocrRegions
        self.detectedCaseNumbers = detectedCaseNumbers
        self.detectedDates = detectedDates
        self.detectedAmounts = detectedAmounts
        self.isHotspot = isHotspot
    }
}

/// 单个 Excel 工作表的轻量抽样预览（仅前 5 行样本，节省 LLM Token）。
struct AIExcelSheetSample: Codable, Equatable, Hashable, Sendable {
    var sheetName: String
    var headerRowNumber: Int
    var columnLetters: [String]
    var headers: [String]
    var sampleRows: [[String]]
    var totalRowCount: Int
}

/// 整个 Excel 工作簿的抽样预览。
struct AIExcelSamplePreview: Codable, Equatable, Hashable, Sendable {
    var sheets: [AIExcelSheetSample]

    var primarySheet: AIExcelSheetSample? { sheets.first }
    var totalRowCount: Int { sheets.reduce(0) { $0 + $1.totalRowCount } }

    func promptSummaryText() -> String {
        var lines: [String] = []
        for sheet in sheets {
            lines.append("### 工作表：\(sheet.sheetName)（表头行 \(sheet.headerRowNumber)，数据共 \(sheet.totalRowCount) 行，以下为前 \(sheet.sampleRows.count) 行样本）")
            let colHeaderLine = zip(sheet.columnLetters, sheet.headers).map { "\($0):\($1)" }
            if !colHeaderLine.isEmpty {
                lines.append("| " + colHeaderLine.map(Self.escapePipe).joined(separator: " | ") + " |")
                lines.append("| " + Array(repeating: "---", count: colHeaderLine.count).joined(separator: " | ") + " |")
                for row in sheet.sampleRows {
                    let padded = (0..<colHeaderLine.count).map { idx in
                        idx < row.count ? Self.escapePipe(row[idx]) : ""
                    }
                    lines.append("| " + padded.joined(separator: " | ") + " |")
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    private static func escapePipe(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "|", with: "\\|")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// LLM 或用户确认的自定义 Excel 列映射规则（支持填列字母如 `"B"` 或表头名如 `"案号"`）。
struct AIExcelColumnMapping: Codable, Equatable, Hashable, Sendable {
    var sheetName: String?
    var headerRowNumber: Int?
    var caseNameColumn: String?
    var caseNumberColumn: String?
    var archiveNumberColumn: String?
    var courtColumn: String?
    var causeOfActionColumn: String?
    var plaintiffColumn: String?
    var defendantColumn: String?
    var stageColumn: String?
    var claimAmountColumn: String?
    var fulfilledAmountColumn: String?
    var deadlineDateColumn: String?
    var deadlineTitleColumn: String?
    var noteColumn: String?
    var extraColumnMappings: [String: String]

    init(
        sheetName: String? = nil,
        headerRowNumber: Int? = nil,
        caseNameColumn: String? = nil,
        caseNumberColumn: String? = nil,
        archiveNumberColumn: String? = nil,
        courtColumn: String? = nil,
        causeOfActionColumn: String? = nil,
        plaintiffColumn: String? = nil,
        defendantColumn: String? = nil,
        stageColumn: String? = nil,
        claimAmountColumn: String? = nil,
        fulfilledAmountColumn: String? = nil,
        deadlineDateColumn: String? = nil,
        deadlineTitleColumn: String? = nil,
        noteColumn: String? = nil,
        extraColumnMappings: [String: String] = [:]
    ) {
        self.sheetName = sheetName
        self.headerRowNumber = headerRowNumber
        self.caseNameColumn = caseNameColumn
        self.caseNumberColumn = caseNumberColumn
        self.archiveNumberColumn = archiveNumberColumn
        self.courtColumn = courtColumn
        self.causeOfActionColumn = causeOfActionColumn
        self.plaintiffColumn = plaintiffColumn
        self.defendantColumn = defendantColumn
        self.stageColumn = stageColumn
        self.claimAmountColumn = claimAmountColumn
        self.fulfilledAmountColumn = fulfilledAmountColumn
        self.deadlineDateColumn = deadlineDateColumn
        self.deadlineTitleColumn = deadlineTitleColumn
        self.noteColumn = noteColumn
        self.extraColumnMappings = extraColumnMappings
    }

    private enum CodingKeys: String, CodingKey {
        case sheetName, headerRowNumber, caseNameColumn, caseNumberColumn, archiveNumberColumn
        case courtColumn, causeOfActionColumn, plaintiffColumn, defendantColumn, stageColumn
        case claimAmountColumn, fulfilledAmountColumn, deadlineDateColumn, deadlineTitleColumn
        case noteColumn, extraColumnMappings
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sheetName = try? container.decodeIfPresent(String.self, forKey: .sheetName)
        self.headerRowNumber = try? container.decodeIfPresent(Int.self, forKey: .headerRowNumber)
        self.caseNameColumn = try? container.decodeIfPresent(String.self, forKey: .caseNameColumn)
        self.caseNumberColumn = try? container.decodeIfPresent(String.self, forKey: .caseNumberColumn)
        self.archiveNumberColumn = try? container.decodeIfPresent(String.self, forKey: .archiveNumberColumn)
        self.courtColumn = try? container.decodeIfPresent(String.self, forKey: .courtColumn)
        self.causeOfActionColumn = try? container.decodeIfPresent(String.self, forKey: .causeOfActionColumn)
        self.plaintiffColumn = try? container.decodeIfPresent(String.self, forKey: .plaintiffColumn)
        self.defendantColumn = try? container.decodeIfPresent(String.self, forKey: .defendantColumn)
        self.stageColumn = try? container.decodeIfPresent(String.self, forKey: .stageColumn)
        self.claimAmountColumn = try? container.decodeIfPresent(String.self, forKey: .claimAmountColumn)
        self.fulfilledAmountColumn = try? container.decodeIfPresent(String.self, forKey: .fulfilledAmountColumn)
        self.deadlineDateColumn = try? container.decodeIfPresent(String.self, forKey: .deadlineDateColumn)
        self.deadlineTitleColumn = try? container.decodeIfPresent(String.self, forKey: .deadlineTitleColumn)
        self.noteColumn = try? container.decodeIfPresent(String.self, forKey: .noteColumn)
        self.extraColumnMappings = (try? container.decodeIfPresent([String: String].self, forKey: .extraColumnMappings)) ?? [:]
    }
}

/// 本地确定性展开的 Excel 映射行。
struct AIExcelMappedRow: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: Int { rowNumber }
    var sheetName: String
    var rowNumber: Int
    var caseName: String?
    var caseNumber: String?
    var archiveNumber: String?
    var court: String?
    var causeOfAction: String?
    var plaintiff: String?
    var defendant: String?
    var stage: String?
    var claimAmount: Double?
    var fulfilledAmount: Double?
    var deadlineDateText: String?
    var deadlineTitle: String?
    var note: String?
    var rawValuesByHeader: [String: String]
    var extraFields: [String: String]
}

/// Layer 0 本地预处理完成的标准文书/截图产物。
struct PreparedIngestDocument: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID
    var sourceFileName: String
    var sourceURL: URL?
    var contentSHA256: String
    var mimeOrUTType: String
    var detectedKindHint: AIDocumentKind
    var pages: [PreparedDocumentPage]
    var excelPreview: AIExcelSamplePreview?
    var isStandardLedgerFastPath: Bool
    var previewJPEGDataByPage: [Int: Data]
    var fileCreatedOrModifiedAt: Date?

    init(
        id: UUID = UUID(),
        sourceFileName: String,
        sourceURL: URL? = nil,
        contentSHA256: String,
        mimeOrUTType: String,
        detectedKindHint: AIDocumentKind,
        pages: [PreparedDocumentPage],
        excelPreview: AIExcelSamplePreview? = nil,
        isStandardLedgerFastPath: Bool = false,
        previewJPEGDataByPage: [Int: Data] = [:],
        fileCreatedOrModifiedAt: Date? = nil
    ) {
        self.id = id
        self.sourceFileName = sourceFileName
        self.sourceURL = sourceURL
        self.contentSHA256 = contentSHA256
        self.mimeOrUTType = mimeOrUTType
        self.detectedKindHint = detectedKindHint
        self.pages = pages
        self.excelPreview = excelPreview
        self.isStandardLedgerFastPath = isStandardLedgerFastPath
        self.previewJPEGDataByPage = previewJPEGDataByPage
        self.fileCreatedOrModifiedAt = fileCreatedOrModifiedAt
    }

    var combinedText: String {
        pages.map(\.reconstructedText).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    var hotspotPageNumbers: [Int] {
        pages.filter(\.isHotspot).map(\.pageNumber)
    }

    var allDetectedCaseNumbers: [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for page in pages {
            for cn in page.detectedCaseNumbers where seen.insert(cn).inserted {
                result.append(cn)
            }
        }
        return result
    }
}

/// 文档预处理错误类型。
enum DocumentIngestionError: Error, LocalizedError, Equatable, Sendable {
    case unreadableImage
    case unreadablePDF
    case unreadableDocx(String)
    case unreadableExcel(String)
    case unsupportedFormat(String)
    case ocrFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableImage:
            return "无法解码图像或截图文件"
        case .unreadablePDF:
            return "无法打开 PDF 文件或该 PDF 不包含任何页面"
        case .unreadableDocx(let detail):
            return "无法解析 Word (.docx) 文档：\(detail)"
        case .unreadableExcel(let detail):
            return "无法解析 Excel (.xlsx) 文件：\(detail)"
        case .unsupportedFormat(let ext):
            return "不支持的文件格式：\(ext)"
        case .ocrFailed(let detail):
            return "本地文字识别失败：\(detail)"
        }
    }
}

// MARK: - Vision Coordinate Layout Reconstructor

/// 将 Vision OCR 的离散文本框按二维坐标重组为 Markdown 表格（ERP 截图）或发言人气泡对话（聊天截图）。
enum VisionLayoutReconstructor {
    private struct LayoutLine {
        var regions: [OCRTextRegion]
        var meanMidY: Double
        var minY: Double
        var maxY: Double
        var minX: Double
        var maxX: Double

        var width: Double { max(0, maxX - minX) }
        var centerX: Double { (minX + maxX) * 0.5 }
    }

    private struct MergedCell {
        var text: String
        var minX: Double
        var maxX: Double
    }

    /// Vision 原点位于左下角 (0,0)；转换为统一左上角归一化坐标 (x: minX, y: 1 - maxY)。
    static func convertVisionBoundingBox(_ box: CGRect) -> CGRectCodable {
        let x = min(max(Double(box.minX), 0.0), 1.0)
        let topY = min(max(1.0 - Double(box.maxY), 0.0), 1.0)
        let width = min(max(Double(box.width), 0.0), 1.0 - x)
        let height = min(max(Double(box.height), 0.0), 1.0 - topY)
        return CGRectCodable(x: x, y: topY, width: width, height: height)
    }

    static func reconstruct(
        regions: [OCRTextRegion]
    ) -> (text: String, isTabularERP: Bool, isChatTranscript: Bool) {
        let cleaned = regions.compactMap { region -> OCRTextRegion? in
            guard let trimmed = region.text.trimmedNonEmpty else { return nil }
            return OCRTextRegion(
                text: trimmed,
                confidence: region.confidence,
                topLeftBoundingBox: region.topLeftBoundingBox
            )
        }
        guard !cleaned.isEmpty else {
            return ("", false, false)
        }

        let lines = clusterIntoLines(cleaned, midYTolerance: 0.018)
        let mergedCellsPerLine = lines.map { mergeCloseRegionsOnLine($0.regions) }

        if let markdownTable = tryBuildTabularERP(lines: lines, cellsPerLine: mergedCellsPerLine) {
            return (markdownTable, true, false)
        }

        if let chatTranscript = tryBuildChatTranscript(lines: lines, cellsPerLine: mergedCellsPerLine) {
            return (chatTranscript, false, true)
        }

        let plainLines = mergedCellsPerLine.map { cells in
            cells.map(\.text).joined(separator: " ")
        }
        return (plainLines.joined(separator: "\n"), false, false)
    }

    // MARK: - Line Clustering

    private static func clusterIntoLines(
        _ regions: [OCRTextRegion],
        midYTolerance: Double
    ) -> [LayoutLine] {
        let sorted = regions.sorted { lhs, rhs in
            let lhsMidY = lhs.topLeftBoundingBox.y + lhs.topLeftBoundingBox.height * 0.5
            let rhsMidY = rhs.topLeftBoundingBox.y + rhs.topLeftBoundingBox.height * 0.5
            if abs(lhsMidY - rhsMidY) > 0.0001 {
                return lhsMidY < rhsMidY
            }
            return lhs.topLeftBoundingBox.x < rhs.topLeftBoundingBox.x
        }

        var lines: [LayoutLine] = []
        for region in sorted {
            let box = region.topLeftBoundingBox
            let midY = box.y + box.height * 0.5
            if var last = lines.last, abs(midY - last.meanMidY) <= midYTolerance {
                let oldCount = Double(last.regions.count)
                last.regions.append(region)
                last.meanMidY = (last.meanMidY * oldCount + midY) / (oldCount + 1.0)
                last.minY = min(last.minY, box.y)
                last.maxY = max(last.maxY, box.y + box.height)
                last.minX = min(last.minX, box.x)
                last.maxX = max(last.maxX, box.x + box.width)
                lines[lines.count - 1] = last
            } else {
                lines.append(LayoutLine(
                    regions: [region],
                    meanMidY: midY,
                    minY: box.y,
                    maxY: box.y + box.height,
                    minX: box.x,
                    maxX: box.x + box.width
                ))
            }
        }

        for idx in lines.indices {
            lines[idx].regions.sort { $0.topLeftBoundingBox.x < $1.topLeftBoundingBox.x }
        }
        return lines
    }

    private static func mergeCloseRegionsOnLine(_ regions: [OCRTextRegion]) -> [MergedCell] {
        var result: [MergedCell] = []
        for region in regions {
            let box = region.topLeftBoundingBox
            let minX = box.x
            let maxX = box.x + box.width
            if var prev = result.last, (minX - prev.maxX) < 0.012 {
                prev.text += " " + region.text
                prev.maxX = max(prev.maxX, maxX)
                result[result.count - 1] = prev
            } else {
                result.append(MergedCell(text: region.text, minX: minX, maxX: maxX))
            }
        }
        return result
    }

    // MARK: - Tabular ERP Reconstruction

    private static func tryBuildTabularERP(
        lines: [LayoutLine],
        cellsPerLine: [[MergedCell]]
    ) -> String? {
        let multiCellIndices = cellsPerLine.indices.filter { cellsPerLine[$0].count >= 3 }
        guard multiCellIndices.count >= 3 else { return nil }

        // 按细胞左边界聚合列锚点
        let allStarts = multiCellIndices
            .flatMap { cellsPerLine[$0].map(\.minX) }
            .sorted()

        var anchors: [(mean: Double, count: Int)] = []
        for x in allStarts {
            if let lastIdx = anchors.indices.last, abs(x - anchors[lastIdx].mean) <= 0.075 {
                let c = anchors[lastIdx].count
                let nextMean = (anchors[lastIdx].mean * Double(c) + x) / Double(c + 1)
                anchors[lastIdx] = (nextMean, c + 1)
            } else {
                anchors.append((x, 1))
            }
        }

        // 过滤仅偶发 1 次的噪点锚点（若超过 3 列时）
        let stableAnchors: [Double]
        let filtered = anchors.filter { $0.count >= 2 }.map(\.mean)
        if filtered.count >= 3 {
            stableAnchors = filtered
        } else if anchors.count >= 3 {
            stableAnchors = anchors.map(\.mean)
        } else {
            return nil
        }

        let columnCount = stableAnchors.count
        guard columnCount >= 3 else { return nil }

        func mapToColumns(_ cells: [MergedCell]) -> [String] {
            var slots = Array(repeating: "", count: columnCount)
            for cell in cells {
                var bestCol = 0
                var bestDist = Double.greatestFiniteMagnitude
                for (colIdx, anchor) in stableAnchors.enumerated() {
                    let dist = abs(cell.minX - anchor)
                    if dist < bestDist {
                        bestDist = dist
                        bestCol = colIdx
                    }
                }
                if slots[bestCol].isEmpty {
                    slots[bestCol] = cell.text
                } else {
                    slots[bestCol] += " " + cell.text
                }
            }
            return slots
        }

        // 验证至少 3 行在列槽中占据 >= 3 个独立列
        let alignedRows = multiCellIndices.filter { idx in
            let slots = mapToColumns(cellsPerLine[idx])
            return slots.filter { !$0.isEmpty }.count >= 3
        }
        guard alignedRows.count >= 3,
              let firstTableRow = alignedRows.first,
              let lastTableRow = alignedRows.last else {
            return nil
        }

        func escapeCell(_ value: String) -> String {
            value.replacingOccurrences(of: "|", with: "\\|")
        }

        var outputLines: [String] = []
        var emittedHeaderSeparator = false

        for idx in lines.indices {
            if idx < firstTableRow || idx > lastTableRow {
                outputLines.append(cellsPerLine[idx].map(\.text).joined(separator: " "))
                continue
            }

            let cells = cellsPerLine[idx]
            let isSingleFullWidthBanner = cells.count == 1 && lines[idx].width > 0.72
            if isSingleFullWidthBanner {
                outputLines.append(cells[0].text)
                continue
            }

            let slots = mapToColumns(cells).map(escapeCell)
            outputLines.append("| " + slots.joined(separator: " | ") + " |")
            if !emittedHeaderSeparator {
                let sep = Array(repeating: "---", count: columnCount).joined(separator: " | ")
                outputLines.append("| " + sep + " |")
                emittedHeaderSeparator = true
            }
        }

        return outputLines.joined(separator: "\n")
    }

    // MARK: - Chat Transcript Reconstruction

    private enum ChatLineRole {
        case navigationTitle
        case timestamp
        case incomingLeft
        case outgoingRight
        case neutral
    }

    private static func tryBuildChatTranscript(
        lines: [LayoutLine],
        cellsPerLine: [[MergedCell]]
    ) -> String? {
        guard lines.count >= 2 else { return nil }

        var roles: [ChatLineRole] = []
        roles.reserveCapacity(lines.count)
        var leftCount = 0
        var rightCount = 0
        var timestampCount = 0

        for idx in lines.indices {
            let line = lines[idx]
            let text = cellsPerLine[idx].map(\.text).joined(separator: " ")

            if isChatTimestamp(text) && line.centerX >= 0.20 && line.centerX <= 0.80 && line.width < 0.60 {
                roles.append(.timestamp)
                timestampCount += 1
                continue
            }

            if line.minY < 0.06 && line.centerX >= 0.25 && line.centerX <= 0.75 && line.width < 0.65 {
                roles.append(.navigationTitle)
                continue
            }

            let isRightAligned = (line.minX >= 0.26 && line.maxX >= 0.72)
                || (line.centerX >= 0.60 && line.minX >= 0.22)
            let isLeftAligned = !isRightAligned && line.minX <= 0.28 && line.maxX <= 0.78

            if isRightAligned {
                roles.append(.outgoingRight)
                rightCount += 1
            } else if isLeftAligned {
                roles.append(.incomingLeft)
                leftCount += 1
            } else {
                roles.append(.neutral)
            }
        }

        let neutralCount = roles.filter { $0 == .neutral }.count
        let bubbleCount = leftCount + rightCount
        let bodyLineCount = bubbleCount + neutralCount
        guard bodyLineCount >= 2, Double(bubbleCount) >= Double(bodyLineCount) * 0.6 else {
            return nil
        }

        var speakerTransitions = 0
        var lastSpeaker: ChatLineRole?
        for role in roles where role == .incomingLeft || role == .outgoingRight {
            if let prev = lastSpeaker, prev != role {
                speakerTransitions += 1
            }
            lastSpeaker = role
        }

        let hasTimestampWithBubbles = timestampCount >= 1 && bubbleCount >= 2
        let hasAlternatingChat = leftCount >= 1 && rightCount >= 1 && (neutralCount == 0 || speakerTransitions >= 2)
        guard hasTimestampWithBubbles || hasAlternatingChat else {
            return nil
        }

        var outputLines: [String] = []
        for idx in lines.indices {
            let text = cellsPerLine[idx].map(\.text).joined(separator: " ")
            switch roles[idx] {
            case .navigationTitle, .neutral:
                outputLines.append(text)
            case .timestamp:
                outputLines.append("[时间] \(text)")
            case .incomingLeft:
                outputLines.append("[对方/群消息] \(text)")
            case .outgoingRight:
                outputLines.append("[我方消息] \(text)")
            }
        }
        return outputLines.joined(separator: "\n")
    }

    private static let chatTimestampRegex = try! NSRegularExpression(
        pattern: #"^(?:(?:昨天|前天|今天|星期[一二三四五六日天]|周[一二三四五六日天]|\d{4}年\d{1,2}月\d{1,2}日|\d{1,2}月\d{1,2}日|\d{4}[-/]\d{1,2}[-/]\d{1,2})\s*)?(?:(?:上午|下午|晚上|凌晨|中午)\s*)?\d{1,2}:\d{2}$"#
    )

    private static func isChatTimestamp(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 32 else { return false }
        let ns = trimmed as NSString
        return chatTimestampRegex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)) != nil
    }
}

// MARK: - Layer 0 Document Ingestion Service

/// Layer 0 零 LLM Token 本地文档/截图/PDF/Excel/Word 预处理服务。
enum DocumentIngestionService {
    static let maxPreviewImageDimension = 1568
    static let previewJPEGQuality = 0.78
    static let scannedPDFTextThreshold = 24
    static let excelSampleRowLimit = 5
    static let maxPDFPreviewPages = 6

    // MARK: - Unified URL Entry Point

    static func prepareURL(_ url: URL) throws -> PreparedIngestDocument {
        let data = try Data(contentsOf: url)
        let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey])
        let fileDate = values?.contentModificationDate ?? values?.creationDate
        let ext = url.pathExtension.lowercased()
        let fileName = url.lastPathComponent

        switch ext {
        case "png", "jpg", "jpeg", "heic", "heif", "tif", "tiff", "bmp", "gif", "webp":
            return try prepareImageData(data, fileName: fileName, sourceURL: url, fileDate: fileDate)
        case "pdf":
            return try preparePDFData(data, fileName: fileName, sourceURL: url, fileDate: fileDate)
        case "xlsx":
            return try prepareXlsxData(data, fileName: fileName, sourceURL: url, fileDate: fileDate)
        case "docx":
            return try prepareDocxData(data, fileName: fileName, sourceURL: url, fileDate: fileDate)
        case "txt", "md", "markdown", "csv", "tsv", "eml", "json", "log":
            let text = String(data: data, encoding: .utf8)
                ?? String(decoding: data, as: UTF8.self)
            let utType = UTType(filenameExtension: ext)?.identifier ?? "public.plain-text"
            return preparePlainText(
                text,
                fileName: fileName,
                mimeOrUTType: utType,
                sourceURL: url,
                fileDate: fileDate,
                rawBytesForHash: data
            )
        default:
            if let text = String(data: data, encoding: .utf8), !text.isEmpty {
                return preparePlainText(
                    text,
                    fileName: fileName,
                    mimeOrUTType: UTType(filenameExtension: ext)?.identifier ?? "public.plain-text",
                    sourceURL: url,
                    fileDate: fileDate,
                    rawBytesForHash: data
                )
            }
            throw DocumentIngestionError.unsupportedFormat(ext.isEmpty ? fileName : ext)
        }
    }

    // MARK: - 1. Images & Screenshots

    static func prepareImageData(
        _ data: Data,
        fileName: String,
        sourceURL: URL? = nil,
        fileDate: Date? = nil
    ) throws -> PreparedIngestDocument {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw DocumentIngestionError.unreadableImage
        }
        let utType = (CGImageSourceGetType(source) as String?) ?? UTType.image.identifier
        return try prepareCGImage(
            cgImage,
            fileName: fileName,
            mimeOrUTType: utType,
            originalData: data,
            sourceURL: sourceURL,
            fileDate: fileDate
        )
    }

    static func prepareCGImage(
        _ cgImage: CGImage,
        fileName: String,
        mimeOrUTType: String = UTType.jpeg.identifier,
        originalData: Data? = nil,
        sourceURL: URL? = nil,
        fileDate: Date? = nil
    ) throws -> PreparedIngestDocument {
        let regions = try runVisionOCR(on: cgImage)
        let layout = VisionLayoutReconstructor.reconstruct(regions: regions)
        let jpegData = encodePreviewJPEG(from: cgImage)
        let fingerprintBytes = originalData ?? jpegData ?? Data()
        let sha256 = ContentFingerprint.sha256Hex(fingerprintBytes)

        let page = makePreparedPage(
            pageNumber: 1,
            totalPageCount: 1,
            text: layout.text,
            ocrRegions: regions
        )
        let kindHint = detectDocumentKindHint(
            fileName: fileName,
            combinedText: layout.text,
            isTabularERP: layout.isTabularERP,
            isChatTranscript: layout.isChatTranscript,
            isExcel: false
        )

        var previews: [Int: Data] = [:]
        if let jpegData {
            previews[1] = jpegData
        }

        return PreparedIngestDocument(
            sourceFileName: fileName,
            sourceURL: sourceURL,
            contentSHA256: sha256,
            mimeOrUTType: mimeOrUTType,
            detectedKindHint: kindHint,
            pages: [page],
            excelPreview: nil,
            isStandardLedgerFastPath: false,
            previewJPEGDataByPage: previews,
            fileCreatedOrModifiedAt: fileDate
        )
    }

    // MARK: - 2. PDFs (Text Layer + Automatic Scanned Page Vision OCR)

    static func preparePDFData(
        _ data: Data,
        fileName: String,
        sourceURL: URL? = nil,
        fileDate: Date? = nil
    ) throws -> PreparedIngestDocument {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw DocumentIngestionError.unreadablePDF
        }

        let totalPages = document.pageCount
        var pages: [PreparedDocumentPage] = []
        pages.reserveCapacity(totalPages)
        var previews: [Int: Data] = [:]
        var anyTabularERP = false
        var anyChatTranscript = false

        for idx in 0..<totalPages {
            let pageNumber = idx + 1
            guard let pdfPage = document.page(at: idx) else { continue }

            let rawNativeText = (pdfPage.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nativeText = normalizeCJKCompatibilityText(rawNativeText)
            var finalText = nativeText
            var ocrRegions: [OCRTextRegion] = []
            var renderedCGImage: CGImage?

            if nativeText.count < scannedPDFTextThreshold {
                if let cgImage = renderPDFPageToCGImage(pdfPage, dpi: 180.0) {
                    renderedCGImage = cgImage
                    let regions = (try? runVisionOCR(on: cgImage)) ?? []
                    let layout = VisionLayoutReconstructor.reconstruct(regions: regions)
                    if !layout.text.isEmpty {
                        finalText = layout.text
                        ocrRegions = regions
                        anyTabularERP = anyTabularERP || layout.isTabularERP
                        anyChatTranscript = anyChatTranscript || layout.isChatTranscript
                    }
                }
            }

            let preparedPage = makePreparedPage(
                pageNumber: pageNumber,
                totalPageCount: totalPages,
                text: finalText,
                ocrRegions: ocrRegions
            )
            pages.append(preparedPage)

            let shouldCapturePreview = (pageNumber == 1 || preparedPage.isHotspot)
                && previews.count < maxPDFPreviewPages
            if shouldCapturePreview {
                let previewImage = renderedCGImage ?? renderPDFPageToCGImage(pdfPage, dpi: 130.0)
                if let previewImage, let jpeg = encodePreviewJPEG(from: previewImage) {
                    previews[pageNumber] = jpeg
                }
            }
        }

        let combinedText = pages.map(\.reconstructedText).joined(separator: "\n")
        let kindHint = detectDocumentKindHint(
            fileName: fileName,
            combinedText: combinedText,
            isTabularERP: anyTabularERP,
            isChatTranscript: anyChatTranscript,
            isExcel: false
        )

        return PreparedIngestDocument(
            sourceFileName: fileName,
            sourceURL: sourceURL,
            contentSHA256: ContentFingerprint.sha256Hex(data),
            mimeOrUTType: UTType.pdf.identifier,
            detectedKindHint: kindHint,
            pages: pages,
            excelPreview: nil,
            isStandardLedgerFastPath: false,
            previewJPEGDataByPage: previews,
            fileCreatedOrModifiedAt: fileDate
        )
    }

    // MARK: - 3. Excel (.xlsx) Sampling, Standard Fast Path & Deterministic Row Expansion

    static func prepareXlsxData(
        _ data: Data,
        fileName: String,
        sourceURL: URL? = nil,
        fileDate: Date? = nil
    ) throws -> PreparedIngestDocument {
        let workbook: XlsxWorkbook
        do {
            workbook = try XlsxReader.read(data: data)
        } catch {
            throw DocumentIngestionError.unreadableExcel(error.localizedDescription)
        }

        let isStandardLedger = matchesStandardLedgerColumns(workbook: workbook)
        var sheetSamples: [AIExcelSheetSample] = []

        for sheet in workbook.sheets {
            let headerInfo = detectHeaderRow(in: sheet)
            let columnLetters = headerInfo.columnLetters
            let headers = headerInfo.headers

            var sampleRows: [[String]] = []
            var totalDataRows = 0

            for row in sheet.rows where row.rowNumber > headerInfo.rowNumber && !row.isHidden {
                let values = columnLetters.map { col in
                    formatExcelCellValue(row.cells[col])
                }
                let hasContent = values.contains { !$0.isEmpty }
                guard hasContent else { continue }
                totalDataRows += 1
                if sampleRows.count < excelSampleRowLimit {
                    sampleRows.append(values)
                }
            }

            sheetSamples.append(AIExcelSheetSample(
                sheetName: sheet.name,
                headerRowNumber: headerInfo.rowNumber,
                columnLetters: columnLetters,
                headers: headers,
                sampleRows: sampleRows,
                totalRowCount: totalDataRows
            ))
        }

        let preview = AIExcelSamplePreview(sheets: sheetSamples)
        let summaryText = preview.promptSummaryText()
        let page = makePreparedPage(
            pageNumber: 1,
            totalPageCount: 1,
            text: summaryText,
            ocrRegions: []
        )

        return PreparedIngestDocument(
            sourceFileName: fileName,
            sourceURL: sourceURL,
            contentSHA256: ContentFingerprint.sha256Hex(data),
            mimeOrUTType: "org.openxmlformats.spreadsheetml.sheet",
            detectedKindHint: .excelLedger,
            pages: [page],
            excelPreview: preview,
            isStandardLedgerFastPath: isStandardLedger,
            previewJPEGDataByPage: [:],
            fileCreatedOrModifiedAt: fileDate
        )
    }

    /// 按确认后的列映射规则，在本地确定性展开全部 Excel 数据行（支持 500+ 行零额外 LLM Token）。
    static func expandExcelRows(
        xlsxData: Data,
        mapping: AIExcelColumnMapping
    ) throws -> [AIExcelMappedRow] {
        let workbook: XlsxWorkbook
        do {
            workbook = try XlsxReader.read(data: xlsxData)
        } catch {
            throw DocumentIngestionError.unreadableExcel(error.localizedDescription)
        }

        let targetSheet: XlsxSheet
        if let requestedName = mapping.sheetName.trimmedNonEmpty {
            if let exact = workbook.sheets.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == requestedName.lowercased()
            }) {
                targetSheet = exact
            } else {
                throw DocumentIngestionError.unreadableExcel("未找到工作表：\(requestedName)")
            }
        } else if let first = workbook.sheets.first {
            targetSheet = first
        } else {
            throw DocumentIngestionError.unreadableExcel("工作簿不包含工作表")
        }

        let detectedHeader = detectHeaderRow(in: targetSheet)
        let headerRowNumber = mapping.headerRowNumber ?? detectedHeader.rowNumber
        let headerRow = targetSheet.rows.first(where: { $0.rowNumber == headerRowNumber })

        var headerByColumn: [String: String] = [:]
        var columnByHeaderLower: [String: String] = [:]
        var orderedColumns: [String] = []

        if let headerRow {
            let sortedCols = headerRow.cells.keys.sorted { excelColumnIndex($0) < excelColumnIndex($1) }
            orderedColumns = sortedCols
            for col in sortedCols {
                let title = (headerRow.cells[col]?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                headerByColumn[col] = title.isEmpty ? col : title
                if !title.isEmpty {
                    let key = title.lowercased()
                    if columnByHeaderLower[key] == nil {
                        columnByHeaderLower[key] = col
                    }
                }
            }
        } else {
            orderedColumns = detectedHeader.columnLetters
            for (col, title) in zip(detectedHeader.columnLetters, detectedHeader.headers) {
                headerByColumn[col] = title
                columnByHeaderLower[title.lowercased()] = col
            }
        }

        func resolveColumn(_ spec: String?) -> String? {
            guard let trimmed = spec.trimmedNonEmpty else { return nil }
            let upper = trimmed.uppercased()
            if isPureExcelColumnLetters(upper),
               headerByColumn[upper] != nil || targetSheet.rows.contains(where: { $0.cells[upper] != nil }) {
                return upper
            }
            if let byHeader = columnByHeaderLower[trimmed.lowercased()] {
                return byHeader
            }
            if let colonIdx = trimmed.firstIndex(of: ":") {
                let prefix = String(trimmed[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if isPureExcelColumnLetters(prefix) {
                    return prefix
                }
            }
            return isPureExcelColumnLetters(upper) ? upper : nil
        }

        let colCaseName = resolveColumn(mapping.caseNameColumn)
        let colCaseNumber = resolveColumn(mapping.caseNumberColumn)
        let colArchive = resolveColumn(mapping.archiveNumberColumn)
        let colCourt = resolveColumn(mapping.courtColumn)
        let colCause = resolveColumn(mapping.causeOfActionColumn)
        let colPlaintiff = resolveColumn(mapping.plaintiffColumn)
        let colDefendant = resolveColumn(mapping.defendantColumn)
        let colStage = resolveColumn(mapping.stageColumn)
        let colClaimAmount = resolveColumn(mapping.claimAmountColumn)
        let colFulfilledAmount = resolveColumn(mapping.fulfilledAmountColumn)
        let colDeadlineDate = resolveColumn(mapping.deadlineDateColumn)
        let colDeadlineTitle = resolveColumn(mapping.deadlineTitleColumn)
        let colNote = resolveColumn(mapping.noteColumn)
        let resolvedExtras: [(String, String)] = mapping.extraColumnMappings.compactMap { key, spec in
            guard let col = resolveColumn(spec) else { return nil }
            return (key, col)
        }

        var mappedRows: [AIExcelMappedRow] = []
        for row in targetSheet.rows where row.rowNumber > headerRowNumber && !row.isHidden {
            let hasAnyNonEmpty = row.cells.values.contains { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard hasAnyNonEmpty else { continue }

            func textValue(_ col: String?) -> String? {
                guard let col else { return nil }
                return formatExcelCellValue(row.cells[col]).trimmedNonEmpty
            }

            func dateValue(_ col: String?) -> String? {
                guard let col, let cell = row.cells[col] else { return nil }
                let raw = cell.value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !raw.isEmpty else { return nil }
                if let serial = Double(raw), serial >= 20_000, serial <= 75_000,
                   let date = XlsxReader.dateFromExcelSerial(serial) {
                    return XlsxReader.formatDateYMD(date)
                }
                return raw
            }

            var rawByHeader: [String: String] = [:]
            for col in orderedColumns {
                if let val = formatExcelCellValue(row.cells[col]).trimmedNonEmpty {
                    rawByHeader[headerByColumn[col] ?? col] = val
                }
            }
            var extras: [String: String] = [:]
            for (key, col) in resolvedExtras {
                if let val = textValue(col) {
                    extras[key] = val
                }
            }

            mappedRows.append(AIExcelMappedRow(
                sheetName: targetSheet.name,
                rowNumber: row.rowNumber,
                caseName: textValue(colCaseName),
                caseNumber: textValue(colCaseNumber),
                archiveNumber: textValue(colArchive),
                court: textValue(colCourt),
                causeOfAction: textValue(colCause),
                plaintiff: textValue(colPlaintiff),
                defendant: textValue(colDefendant),
                stage: textValue(colStage),
                claimAmount: textValue(colClaimAmount).flatMap(parseNumericAmount),
                fulfilledAmount: textValue(colFulfilledAmount).flatMap(parseNumericAmount),
                deadlineDateText: dateValue(colDeadlineDate),
                deadlineTitle: textValue(colDeadlineTitle),
                note: textValue(colNote),
                rawValuesByHeader: rawByHeader,
                extraFields: extras
            ))
        }

        return mappedRows
    }

    // MARK: - 4. Word (.docx)

    static func prepareDocxData(
        _ data: Data,
        fileName: String,
        sourceURL: URL? = nil,
        fileDate: Date? = nil
    ) throws -> PreparedIngestDocument {
        let entries: [String: Data]
        do {
            entries = try ZipArchiveReader.extractEntries(from: data)
        } catch {
            throw DocumentIngestionError.unreadableDocx(error.localizedDescription)
        }
        guard let documentXML = entries["word/document.xml"] else {
            throw DocumentIngestionError.unreadableDocx("缺少 word/document.xml")
        }

        let delegate = DocxDocumentXMLDelegate()
        let parser = XMLParser(data: documentXML)
        parser.delegate = delegate
        guard parser.parse(), delegate.failureMessage == nil else {
            throw DocumentIngestionError.unreadableDocx(delegate.failureMessage ?? "XML 解析失败")
        }

        let pageTexts = paginateDocxPages(delegate.pages)
        let total = max(1, pageTexts.count)
        let preparedPages = pageTexts.enumerated().map { idx, text in
            makePreparedPage(
                pageNumber: idx + 1,
                totalPageCount: total,
                text: text,
                ocrRegions: []
            )
        }
        let combined = preparedPages.map(\.reconstructedText).joined(separator: "\n")
        let kindHint = detectDocumentKindHint(
            fileName: fileName,
            combinedText: combined,
            isTabularERP: false,
            isChatTranscript: false,
            isExcel: false
        )

        return PreparedIngestDocument(
            sourceFileName: fileName,
            sourceURL: sourceURL,
            contentSHA256: ContentFingerprint.sha256Hex(data),
            mimeOrUTType: "org.openxmlformats.wordprocessingml.document",
            detectedKindHint: kindHint,
            pages: preparedPages,
            excelPreview: nil,
            isStandardLedgerFastPath: false,
            previewJPEGDataByPage: [:],
            fileCreatedOrModifiedAt: fileDate
        )
    }

    // MARK: - 5. Plain Text / CSV / Pasteboard

    static func preparePlainText(
        _ text: String,
        fileName: String = "粘贴文本.txt",
        mimeOrUTType: String = "public.plain-text",
        sourceURL: URL? = nil,
        fileDate: Date? = nil,
        rawBytesForHash: Data? = nil
    ) -> PreparedIngestDocument {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let chunks = splitTextIntoLogicalPages(normalized, maxCharsPerPage: 3200)
        let total = max(1, chunks.count)
        let pages = chunks.enumerated().map { idx, chunk in
            makePreparedPage(
                pageNumber: idx + 1,
                totalPageCount: total,
                text: chunk,
                ocrRegions: []
            )
        }
        let kindHint = detectDocumentKindHint(
            fileName: fileName,
            combinedText: normalized,
            isTabularERP: false,
            isChatTranscript: false,
            isExcel: false
        )
        let bytes = rawBytesForHash ?? Data(text.utf8)

        return PreparedIngestDocument(
            sourceFileName: fileName,
            sourceURL: sourceURL,
            contentSHA256: ContentFingerprint.sha256Hex(bytes),
            mimeOrUTType: mimeOrUTType,
            detectedKindHint: kindHint,
            pages: pages,
            excelPreview: nil,
            isStandardLedgerFastPath: false,
            previewJPEGDataByPage: [:],
            fileCreatedOrModifiedAt: fileDate
        )
    }

    // MARK: - Regex Entity Extraction & Hotspot Detection

    static func extractCaseNumbers(from text: String) -> [String] {
        extractUniqueMatches(caseNumberRegex, in: text)
    }

    static func extractDates(from text: String) -> [String] {
        extractUniqueMatches(dateRegex, in: text)
    }

    static func extractAmounts(from text: String) -> [String] {
        extractUniqueMatches(amountRegex, in: text)
    }

    static func detectDocumentKindHint(
        fileName: String,
        combinedText: String,
        isTabularERP: Bool,
        isChatTranscript: Bool,
        isExcel: Bool
    ) -> AIDocumentKind {
        if isExcel { return .excelLedger }
        let sample = "\(fileName)\n\(String(combinedText.prefix(2500)))"

        if isChatTranscript
            || containsAny(sample, ["微信聊天", "聊天记录", "[对方/群消息]", "[我方消息]"]) {
            return .chatScreenshot
        }
        if containsAny(sample, ["送达回证", "电子送达确认", "签收日期"]) {
            return .deliveryReceipt
        }
        if containsAny(sample, ["传票", "开庭通知", "应诉通知书", "举证通知书"]) {
            return .courtSummons
        }
        if containsAny(sample, ["民事判决书", "民事裁定书", "行政判决书", "民事调解书", "仲裁裁决书", "判决如下", "裁定如下"]) {
            return .courtRulingOrJudgment
        }
        if isTabularERP
            || containsAny(sample, ["付款审批", "报销审批", "审批单", "审批流程", "OA审批", "ERP"]) {
            return .erpScreenshot
        }
        if containsAny(sample, ["增值税专用发票", "增值税普通发票", "电子发票", "发票号码", "银行回单", "电子回单", "交易流水", "收款收据", "诉讼费", "保全费", "价税合计"]) {
            return .invoiceOrReceipt
        }
        if containsAny(sample, ["民事起诉状", "起诉状", "答辩状", "反诉状", "证据清单", "财产保全申请书", "强制执行申请书", "律师函"]) {
            return .pleadingOrEvidence
        }
        return .generalNotice
    }

    // MARK: - Internal Helpers

    private static func makePreparedPage(
        pageNumber: Int,
        totalPageCount: Int,
        text: String,
        ocrRegions: [OCRTextRegion]
    ) -> PreparedDocumentPage {
        let caseNumbers = extractCaseNumbers(from: text)
        let dates = extractDates(from: text)
        let amounts = extractAmounts(from: text)

        let isEdgePage = (pageNumber == 1 || pageNumber == totalPageCount)
        let hasHotspotSignal = !caseNumbers.isEmpty
            || !amounts.isEmpty
            || containsAny(text, hotspotKeywords)
        let isHotspot = isEdgePage || hasHotspotSignal

        return PreparedDocumentPage(
            pageNumber: pageNumber,
            reconstructedText: text,
            ocrRegions: ocrRegions,
            detectedCaseNumbers: caseNumbers,
            detectedDates: dates,
            detectedAmounts: amounts,
            isHotspot: isHotspot
        )
    }

    private static func runVisionOCR(on cgImage: CGImage) throws -> [OCRTextRegion] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw DocumentIngestionError.ocrFailed(error.localizedDescription)
        }

        let observations = request.results ?? []
        var regions: [OCRTextRegion] = []
        regions.reserveCapacity(observations.count)
        for observation in observations {
            guard let top = observation.topCandidates(1).first,
                  let trimmed = top.string.trimmedNonEmpty else {
                continue
            }
            regions.append(OCRTextRegion(
                text: trimmed,
                confidence: top.confidence,
                topLeftBoundingBox: VisionLayoutReconstructor.convertVisionBoundingBox(observation.boundingBox)
            ))
        }
        return regions
    }

    private static func renderPDFPageToCGImage(_ page: PDFPage, dpi: Double) -> CGImage? {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 1, bounds.height > 1 else { return nil }

        let desiredScale = dpi / 72.0
        let maxEdgePixels = 2200.0
        let cappedScale = min(desiredScale, maxEdgePixels / Double(max(bounds.width, bounds.height)))
        let pixelWidth = max(1, Int((Double(bounds.width) * cappedScale).rounded()))
        let pixelHeight = max(1, Int((Double(bounds.height) * cappedScale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: CGFloat(cappedScale), y: CGFloat(cappedScale))
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    static func encodePreviewJPEG(
        from cgImage: CGImage,
        maxDimension: Int = maxPreviewImageDimension,
        quality: Double = previewJPEGQuality
    ) -> Data? {
        let targetImage: CGImage
        let longest = max(cgImage.width, cgImage.height)
        if longest > maxDimension, longest > 0 {
            let scale = Double(maxDimension) / Double(longest)
            let newW = max(1, Int((Double(cgImage.width) * scale).rounded()))
            let newH = max(1, Int((Double(cgImage.height) * scale).rounded()))
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let ctx = CGContext(
                data: nil,
                width: newW,
                height: newH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) {
                ctx.interpolationQuality = .high
                ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: newW, height: newH))
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: newW, height: newH))
                targetImage = ctx.makeImage() ?? cgImage
            } else {
                targetImage = cgImage
            }
        } else {
            targetImage = cgImage
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
        ]
        CGImageDestinationAddImage(dest, targetImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    // MARK: - Excel Helpers

    private static func matchesStandardLedgerColumns(workbook: XlsxWorkbook) -> Bool {
        let standardHeaderSet = Set(CaseLedgerCodec.headers)
        for sheet in workbook.sheets {
            for row in sheet.rows.prefix(10) {
                var matchedHeaders: Set<String> = []
                for cell in row.cells.values {
                    let h = cell.value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if standardHeaderSet.contains(h) {
                        matchedHeaders.insert(h)
                    }
                }
                if matchedHeaders.count >= 3
                    && (matchedHeaders.contains("档案号")
                        || matchedHeaders.contains("案号")
                        || matchedHeaders.contains("原告")) {
                    return true
                }
            }
        }
        return false
    }

    private static func detectHeaderRow(
        in sheet: XlsxSheet
    ) -> (rowNumber: Int, columnLetters: [String], headers: [String]) {
        for row in sheet.rows.prefix(10) where !row.isHidden {
            let nonEmptyCols = row.cells.keys
                .filter { !(row.cells[$0]?.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) }
                .sorted { excelColumnIndex($0) < excelColumnIndex($1) }
            if nonEmptyCols.count >= 2 {
                let headers = nonEmptyCols.map {
                    (row.cells[$0]?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                }
                return (row.rowNumber, nonEmptyCols, headers)
            }
        }

        if let first = sheet.rows.first {
            let cols = first.cells.keys.sorted { excelColumnIndex($0) < excelColumnIndex($1) }
            let headers = cols.map {
                (first.cells[$0]?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return (first.rowNumber, cols, headers)
        }
        return (1, [], [])
    }

    private static func formatExcelCellValue(_ cell: XlsxCell?) -> String {
        guard let cell else { return "" }
        return cell.value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func excelColumnIndex(_ letters: String) -> Int {
        var result = 0
        for scalar in letters.uppercased().unicodeScalars {
            guard scalar.value >= 65 && scalar.value <= 90 else { break }
            result = result * 26 + Int(scalar.value - 64)
        }
        return result
    }

    private static func isPureExcelColumnLetters(_ text: String) -> Bool {
        guard !text.isEmpty, text.count <= 3 else { return false }
        return text.unicodeScalars.allSatisfy { $0.value >= 65 && $0.value <= 90 }
    }

    private static func parseNumericAmount(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let isWanYuan = text.contains("万")
        text = text
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "￥", with: "")
            .replacingOccurrences(of: "人民币", with: "")
            .replacingOccurrences(of: "万元", with: "")
            .replacingOccurrences(of: "万", with: "")
            .replacingOccurrences(of: "元", with: "")
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(text), value.isFinite else { return nil }
        return isWanYuan ? value * 10_000.0 : value
    }

    private static func paginateDocxPages(_ rawPages: [String]) -> [String] {
        var result: [String] = []
        for raw in rawPages {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            result.append(contentsOf: splitTextIntoLogicalPages(trimmed, maxCharsPerPage: 3200))
        }
        return result.isEmpty ? [""] : result
    }

    private static func splitTextIntoLogicalPages(_ text: String, maxCharsPerPage: Int) -> [String] {
        guard text.count > maxCharsPerPage else {
            return [text]
        }
        let paragraphs = text.components(separatedBy: "\n")
        var pages: [String] = []
        var buffer = ""
        for para in paragraphs {
            if !buffer.isEmpty && (buffer.count + para.count + 1) > maxCharsPerPage {
                pages.append(buffer)
                buffer = para
            } else {
                buffer = buffer.isEmpty ? para : "\(buffer)\n\(para)"
            }
        }
        if !buffer.isEmpty {
            pages.append(buffer)
        }
        return pages.isEmpty ? [text] : pages
    }

    private static func extractUniqueMatches(_ regex: NSRegularExpression, in text: String) -> [String] {
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        var seen: Set<String> = []
        var result: [String] = []
        for match in matches {
            let value = nsText.substring(with: match.range).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, seen.insert(value).inserted {
                result.append(value)
            }
        }
        return result
    }

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }

    private static let hotspotKeywords: [String] = [
        "判决如下", "裁定如下", "开庭时间", "开庭地点", "举证期限", "答辩期",
        "上诉", "送达", "签收", "调解协议", "价税合计", "合计金额", "实付",
        "付款金额", "执行", "保全", "查封", "冻结", "违约金", "履行期限",
    ]

    /// 将 macOS PDFKit / PingFang CMap 常见的康熙部首（U+2F00..2FDF）、CJK 扩展部首（U+2E80..2EFF，如 `⺠`→`民`、`⻚`→`页`、`⻓`→`长`）与 CJK 兼容汉字归一化为标准 CJK 统一表意文字，同时无损保留中文全角标点。
    static func normalizeCJKCompatibilityText(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isCJKRadicalOrCompatibilityScalar) else {
            return text
        }
        var output = ""
        output.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if let mapped = cjkSupplementRadicalToUnified[scalar.value] {
                output += mapped
            } else if isCJKRadicalOrCompatibilityScalar(scalar) {
                output += String(scalar).precomposedStringWithCompatibilityMapping
            } else {
                output.unicodeScalars.append(scalar)
            }
        }
        return output
    }

    private static let cjkSupplementRadicalToUnified: [UInt32: String] = [
        0x2E9F: "母",
        0x2EA0: "民",
        0x2EA9: "王",
        0x2EB6: "羊",
        0x2EC4: "西",
        0x2EC5: "见",
        0x2EC6: "角",
        0x2EC9: "贝",
        0x2ECB: "车",
        0x2ED1: "長",
        0x2ED3: "长",
        0x2ED4: "门",
        0x2ED8: "青",
        0x2ED9: "韦",
        0x2EDA: "页",
        0x2EDB: "风",
        0x2EDC: "飞",
        0x2EE1: "食",
        0x2EE2: "马",
        0x2EE3: "骨",
        0x2EE4: "鬼",
        0x2EE5: "鱼",
        0x2EE6: "鸟",
        0x2EE7: "卤",
        0x2EE8: "麦",
        0x2EE9: "黄",
        0x2EEA: "黾",
        0x2EEC: "齐",
        0x2EEE: "齿",
        0x2EF0: "龙",
        0x2EF3: "龟",
    ]

    private static func isCJKRadicalOrCompatibilityScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (0x2E80...0x2FDF).contains(v)
            || (0xF900...0xFAFF).contains(v)
            || (0x2F800...0x2FA1F).contains(v)
    }

    private static let caseNumberRegex = try! NSRegularExpression(
        pattern: #"[（(\[〔【]\s*(?:19|20)\d{2}\s*[）)\]〕】]\s*[\u4e00-\u9fff]{1,6}\d{0,4}[\u4e00-\u9fff]{1,8}第?\d{1,8}号"#
    )

    private static let dateRegex = try! NSRegularExpression(
        pattern: #"(?:19|20)\d{2}(?:[-/.]\d{1,2}[-/.]\d{1,2}|年\d{1,2}月\d{1,2}日)"#
    )

    private static let amountRegex = try! NSRegularExpression(
        pattern: #"(?:(?:[¥￥]|人民币\s*)\d[\d,]*(?:\.\d{1,2})?(?:万?元)?|\d[\d,]*(?:\.\d{1,2})?\s*(?:万元|元))"#
    )
}

// MARK: - Word (.docx) XML Parser Delegate

private final class DocxDocumentXMLDelegate: NSObject, XMLParserDelegate {
    var pages: [String] = []
    var failureMessage: String?

    private var currentPageBlocks: [String] = []
    private var insideText = false
    private var insideTable = false
    private var currentParagraph = ""
    private var currentTableRows: [[String]] = []
    private var currentRowCells: [String] = []
    private var currentCellParagraphs: [String] = []

    private func localName(_ elementName: String) -> String {
        if let idx = elementName.lastIndex(of: ":") {
            return String(elementName[elementName.index(after: idx)...])
        }
        return elementName
    }

    private func flushCurrentPage() {
        let content = currentPageBlocks.joined(separator: "\n")
        if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pages.append(content)
        }
        currentPageBlocks = []
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch localName(elementName) {
        case "tbl":
            insideTable = true
            currentTableRows = []
        case "tr":
            if insideTable { currentRowCells = [] }
        case "tc":
            if insideTable { currentCellParagraphs = [] }
        case "p":
            currentParagraph = ""
        case "t":
            insideText = true
        case "tab":
            currentParagraph += "\t"
        case "cr":
            currentParagraph += "\n"
        case "br":
            let breakType = attributeDict["w:type"] ?? attributeDict["type"]
            if breakType == "page" && !insideTable {
                if let trimmed = currentParagraph.trimmedNonEmpty {
                    currentPageBlocks.append(trimmed)
                    currentParagraph = ""
                }
                flushCurrentPage()
            } else {
                currentParagraph += "\n"
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideText {
            currentParagraph += string
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch localName(elementName) {
        case "t":
            insideText = false
        case "p":
            let trimmed = currentParagraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if insideTable {
                if !trimmed.isEmpty {
                    currentCellParagraphs.append(trimmed)
                }
            } else if !trimmed.isEmpty {
                currentPageBlocks.append(trimmed)
            }
            currentParagraph = ""
        case "tc":
            if insideTable {
                let cellText = currentCellParagraphs.joined(separator: " ")
                    .replacingOccurrences(of: "|", with: "\\|")
                currentRowCells.append(cellText)
                currentCellParagraphs = []
            }
        case "tr":
            if insideTable, !currentRowCells.isEmpty {
                currentTableRows.append(currentRowCells)
                currentRowCells = []
            }
        case "tbl":
            if insideTable, !currentTableRows.isEmpty {
                let maxCols = currentTableRows.map(\.count).max() ?? 1
                var mdLines: [String] = []
                for (rowIdx, row) in currentTableRows.enumerated() {
                    let padded = (0..<maxCols).map { $0 < row.count ? row[$0] : "" }
                    mdLines.append("| " + padded.joined(separator: " | ") + " |")
                    if rowIdx == 0 {
                        let sep = Array(repeating: "---", count: maxCols).joined(separator: " | ")
                        mdLines.append("| " + sep + " |")
                    }
                }
                currentPageBlocks.append(mdLines.joined(separator: "\n"))
            }
            currentTableRows = []
            insideTable = false
        case "body":
            flushCurrentPage()
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failureMessage = parseError.localizedDescription
    }
}

// MARK: - Layer 1 Token-Saving Local Read-Only Tools

/// 供 OpenAI / Anthropic / Ollama 统一序列化的只读工具定义。
struct AIToolDefinition: Codable, Equatable, Hashable, Sendable {
    var name: String
    var description: String
    var parametersSchema: AIJSONValue

    var openAIWireValue: AIJSONValue {
        .object([
            "type": .string("function"),
            "function": .object([
                "name": .string(name),
                "description": .string(description),
                "parameters": parametersSchema,
            ]),
        ])
    }

    var anthropicWireValue: AIJSONValue {
        .object([
            "name": .string(name),
            "description": .string(description),
            "input_schema": parametersSchema,
        ])
    }

    var ollamaWireValue: AIJSONValue {
        openAIWireValue
    }
}

/// 5 个零幻觉本地只读工具运行时：让模型按需翻页、检索文书、查询案件/人员库与审计历史。
struct AILocalToolRuntime {
    let documents: [PreparedIngestDocument]
    let appData: AppData
    let auditEntries: [AuditLogEntry]

    init(
        documents: [PreparedIngestDocument],
        appData: AppData,
        auditEntries: [AuditLogEntry] = []
    ) {
        self.documents = documents
        self.appData = appData
        self.auditEntries = auditEntries
    }

    static let toolDefinitions: [AIToolDefinition] = [
        AIToolDefinition(
            name: "get_document_manifest",
            description: "获取指定预处理文档的页数、识别类别、热点页列表及每页案号/日期/金额摘要，避免整份盲读浪费 Token。",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "doc_id": .object([
                        "type": .string("string"),
                        "description": .string("文档 UUID 或文件名"),
                    ]),
                ]),
                "required": .array([.string("doc_id")]),
            ])
        ),
        AIToolDefinition(
            name: "read_pages",
            description: "按 1-based 页码精准读取指定文档的一页或多页重建文本（单次最多 8 页）。",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "doc_id": .object([
                        "type": .string("string"),
                        "description": .string("文档 UUID 或文件名"),
                    ]),
                    "pages": .object([
                        "type": .string("array"),
                        "items": .object(["type": .string("integer")]),
                        "description": .string("需要读取的 1-based 页码数组，例如 [1, 3, 5]"),
                    ]),
                ]),
                "required": .array([.string("doc_id"), .string("pages")]),
            ])
        ),
        AIToolDefinition(
            name: "search_in_document",
            description: "在指定文档全文中检索关键词（如案号、送达、判决如下、金额、姓名），返回命中页码与上下文摘录。",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "doc_id": .object([
                        "type": .string("string"),
                        "description": .string("文档 UUID 或文件名；传 * 可跨全部已加载文档检索"),
                    ]),
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("检索关键词"),
                    ]),
                ]),
                "required": .array([.string("doc_id"), .string("query")]),
            ])
        ),
        AIToolDefinition(
            name: "lookup_workspace_entities",
            description: "查询本地 Netlas 工作区中的既有案件（含案号/法院/阶段/未完成节点）与人员库（含别名/律所/电话），用于精准归属消歧。",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "query": .object([
                        "type": .string("string"),
                        "description": .string("案号、案件名、当事人名称、简称/别名或法院名"),
                    ]),
                ]),
                "required": .array([.string("query")]),
            ])
        ),
        AIToolDefinition(
            name: "get_case_recent_audit",
            description: "查询指定既有案件最近的审计操作记录（含改期、票据录入、AI 入库记录），防止重复入库并辅助判断改期 vs 新增节点。",
            parametersSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "project_id": .object([
                        "type": .string("string"),
                        "description": .string("既有案件 UUID"),
                    ]),
                ]),
                "required": .array([.string("project_id")]),
            ])
        ),
    ]

    func executeToolCall(name: String, argumentsJSON: String) -> String {
        let parsedArgs: AIJSONValue
        if let data = argumentsJSON.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(AIJSONValue.self, from: data) {
            parsedArgs = decoded
        } else {
            parsedArgs = .object([:])
        }

        let response: AIJSONValue
        switch name {
        case "get_document_manifest":
            response = handleGetDocumentManifest(args: parsedArgs)
        case "read_pages":
            response = handleReadPages(args: parsedArgs)
        case "search_in_document":
            response = handleSearchInDocument(args: parsedArgs)
        case "lookup_workspace_entities":
            response = handleLookupWorkspaceEntities(args: parsedArgs)
        case "get_case_recent_audit":
            response = handleGetCaseRecentAudit(args: parsedArgs)
        default:
            response = .object(["error": .string("未知工具：\(name)")])
        }
        return response.compactJSONString()
    }

    /// 构造高信噪比首轮上下文：4 页及以内直接附带全文，长文档附带目录与热点页，并注入本地案件/人员/审计提示。
    static func buildSmartInitialContext(
        for doc: PreparedIngestDocument,
        lockedProjectID: UUID?,
        appData: AppData,
        auditEntries: [AuditLogEntry]
    ) -> String {
        var sections: [String] = []

        var metaLines = [
            "## 待识别文书信息",
            "- doc_id: \(doc.id.uuidString)",
            "- 文件名: \(doc.sourceFileName)",
            "- 预判文书类型: \(doc.detectedKindHint.label) (\(doc.detectedKindHint.rawValue))",
            "- 页数: \(doc.pages.count)",
            "- 内容指纹(SHA-256前16位): \(String(doc.contentSHA256.prefix(16)))",
        ]
        if let fileDate = doc.fileCreatedOrModifiedAt {
            metaLines.append("- 文件时间: \(XlsxReader.formatDateYMD(fileDate))")
        }
        if doc.isStandardLedgerFastPath {
            metaLines.append("- 提示: 已命中 Netlas 标准 16 列台账快通道")
        }
        sections.append(metaLines.joined(separator: "\n"))

        if let excelPreview = doc.excelPreview {
            sections.append("## Excel 抽样预览（仅发送前 5 行样本，请输出列映射或抽取结论）\n\(excelPreview.promptSummaryText())")
        } else if doc.pages.count <= 4 {
            var pageBlocks: [String] = ["## 文档全文"]
            for page in doc.pages {
                pageBlocks.append("### 第 \(page.pageNumber) 页\n\(page.reconstructedText)")
            }
            sections.append(pageBlocks.joined(separator: "\n\n"))
        } else {
            var manifestLines = ["## 长文档目录与热点页（共 \(doc.pages.count) 页；其余页面可调用 read_pages / search_in_document 按需读取）"]
            for page in doc.pages {
                let tag = page.isHotspot ? "[热点]" : "[普通]"
                let cnText = page.detectedCaseNumbers.isEmpty ? "" : " 案号:\(page.detectedCaseNumbers.joined(separator: ","))"
                let amtText = page.detectedAmounts.isEmpty ? "" : " 金额:\(page.detectedAmounts.prefix(2).joined(separator: ","))"
                let snippet = String(page.reconstructedText.replacingOccurrences(of: "\n", with: " ").prefix(80))
                manifestLines.append("- 第 \(page.pageNumber) 页 \(tag)（\(page.reconstructedText.count)字）\(cnText)\(amtText)：\(snippet)")
            }
            sections.append(manifestLines.joined(separator: "\n"))

            let hotspotsToInline = doc.pages.filter(\.isHotspot).prefix(4)
            if !hotspotsToInline.isEmpty {
                var inlineBlocks = ["## 已预加载的热点页正文"]
                for page in hotspotsToInline {
                    inlineBlocks.append("### 第 \(page.pageNumber) 页\n\(page.reconstructedText)")
                }
                sections.append(inlineBlocks.joined(separator: "\n\n"))
            }
        }

        // 注入本地工作区实体提示（单轮即可高准确度消歧）
        let personNamesByID = Dictionary(
            appData.persons.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )

        var entityHints: [String] = []
        if let lockedProjectID,
           let lockedProject = appData.projects.first(where: { $0.id == lockedProjectID }) {
            entityHints.append("### 当前锁定案件（优先归属该案）")
            entityHints.append(compactProjectSummary(
                lockedProject,
                nodes: appData.nodes.filter { $0.projectID == lockedProject.id },
                personNamesByID: personNamesByID,
                auditEntries: auditEntries
            ))
        }

        let detectedCaseNumbers = doc.allDetectedCaseNumbers
        var matchedProjects: [Project] = []
        var seenProjectIDs: Set<UUID> = lockedProjectID.map { [$0] } ?? []

        if !detectedCaseNumbers.isEmpty {
            for project in appData.projects where !seenProjectIDs.contains(project.id) {
                let projectDockets = project.allCaseNumbers.map(Self.normalizedDocket)
                let docDockets = detectedCaseNumbers.map(Self.normalizedDocket)
                if projectDockets.contains(where: { p in docDockets.contains(where: { d in p == d || p.contains(d) || d.contains(p) }) }) {
                    matchedProjects.append(project)
                    seenProjectIDs.insert(project.id)
                }
            }
        }

        if matchedProjects.isEmpty {
            let docTextSample = doc.combinedText
            for project in appData.projects where !seenProjectIDs.contains(project.id) {
                if !project.name.isEmpty && docTextSample.contains(project.name) {
                    matchedProjects.append(project)
                    seenProjectIDs.insert(project.id)
                    if matchedProjects.count >= 3 { break }
                }
            }
        }

        if !matchedProjects.isEmpty {
            entityHints.append("### 本地疑似关联案件候选")
            for project in matchedProjects.prefix(4) {
                entityHints.append(compactProjectSummary(
                    project,
                    nodes: appData.nodes.filter { $0.projectID == project.id },
                    personNamesByID: personNamesByID,
                    auditEntries: auditEntries
                ))
            }
        }

        if !entityHints.isEmpty {
            sections.append("## 工作区上下文提示\n" + entityHints.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }

    func buildSmartInitialContext(for doc: PreparedIngestDocument, lockedProjectID: UUID? = nil) -> String {
        Self.buildSmartInitialContext(
            for: doc,
            lockedProjectID: lockedProjectID,
            appData: appData,
            auditEntries: auditEntries
        )
    }

    // MARK: - Tool Implementations

    private func resolveDocument(_ rawID: String?) -> PreparedIngestDocument? {
        guard let key = rawID.trimmedNonEmpty else {
            return documents.count == 1 ? documents[0] : nil
        }
        if let uuid = UUID(uuidString: key),
           let exact = documents.first(where: { $0.id == uuid }) {
            return exact
        }
        if let byName = documents.first(where: {
            $0.sourceFileName.localizedCaseInsensitiveCompare(key) == .orderedSame
        }) {
            return byName
        }
        return documents.first(where: {
            $0.id.uuidString.lowercased().hasPrefix(key.lowercased())
                || $0.sourceFileName.localizedCaseInsensitiveContains(key)
        })
    }

    private func handleGetDocumentManifest(args: AIJSONValue) -> AIJSONValue {
        guard let doc = resolveDocument(args["doc_id"]?.stringValue) else {
            return .object(["error": .string("未找到指定文档")])
        }

        let pageItems: [AIJSONValue] = doc.pages.map { page in
            let snippet = String(page.reconstructedText.replacingOccurrences(of: "\n", with: " ").prefix(120))
            return .object([
                "page_number": .int(page.pageNumber),
                "char_count": .int(page.reconstructedText.count),
                "is_hotspot": .bool(page.isHotspot),
                "case_numbers": .array(page.detectedCaseNumbers.map { .string($0) }),
                "dates": .array(page.detectedDates.map { .string($0) }),
                "amounts": .array(page.detectedAmounts.map { .string($0) }),
                "snippet": .string(snippet),
            ])
        }

        var payload: [String: AIJSONValue] = [
            "doc_id": .string(doc.id.uuidString),
            "file_name": .string(doc.sourceFileName),
            "detected_kind": .string(doc.detectedKindHint.rawValue),
            "page_count": .int(doc.pages.count),
            "hotspot_pages": .array(doc.hotspotPageNumbers.map { .int($0) }),
            "is_standard_ledger_fast_path": .bool(doc.isStandardLedgerFastPath),
            "pages": .array(pageItems),
        ]

        if let excel = doc.excelPreview {
            payload["excel_sheets"] = .array(excel.sheets.map { sheet in
                .object([
                    "sheet_name": .string(sheet.sheetName),
                    "total_row_count": .int(sheet.totalRowCount),
                    "headers": .array(sheet.headers.map { .string($0) }),
                ])
            })
        }
        return .object(payload)
    }

    private func handleReadPages(args: AIJSONValue) -> AIJSONValue {
        guard let doc = resolveDocument(args["doc_id"]?.stringValue) else {
            return .object(["error": .string("未找到指定文档")])
        }
        let requestedNumbers: [Int]
        if let arr = args["pages"]?.arrayValue {
            requestedNumbers = arr.compactMap(\.intValue)
        } else if let single = args["pages"]?.intValue {
            requestedNumbers = [single]
        } else {
            requestedNumbers = []
        }

        guard !requestedNumbers.isEmpty else {
            return .object(["error": .string("pages 参数为空或格式无效")])
        }

        var seen: Set<Int> = []
        let bounded = requestedNumbers.filter { $0 >= 1 && $0 <= doc.pages.count && seen.insert($0).inserted }.prefix(8)
        let pageByNum = Dictionary(doc.pages.map { ($0.pageNumber, $0) }, uniquingKeysWith: { first, _ in first })

        let items: [AIJSONValue] = bounded.compactMap { num in
            guard let page = pageByNum[num] else { return nil }
            return .object([
                "page_number": .int(page.pageNumber),
                "text": .string(page.reconstructedText),
            ])
        }

        return .object([
            "doc_id": .string(doc.id.uuidString),
            "file_name": .string(doc.sourceFileName),
            "total_pages": .int(doc.pages.count),
            "pages": .array(items),
        ])
    }

    private func handleSearchInDocument(args: AIJSONValue) -> AIJSONValue {
        guard let query = args["query"]?.stringValue.trimmedNonEmpty else {
            return .object(["error": .string("query 参数不能为空")])
        }
        let docIDArg = args["doc_id"]?.stringValue.trimmedNonEmpty
        let targetDocs: [PreparedIngestDocument]
        if docIDArg == nil || docIDArg == "*" {
            targetDocs = documents
        } else if let doc = resolveDocument(docIDArg) {
            targetDocs = [doc]
        } else {
            return .object(["error": .string("未找到指定文档")])
        }

        var hits: [AIJSONValue] = []
        for doc in targetDocs {
            for page in doc.pages {
                let text = page.reconstructedText
                var searchStart = text.startIndex
                while let range = text.range(of: query, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
                    let snippetStart = text.index(range.lowerBound, offsetBy: -60, limitedBy: text.startIndex) ?? text.startIndex
                    let snippetEnd = text.index(range.upperBound, offsetBy: 100, limitedBy: text.endIndex) ?? text.endIndex
                    let excerpt = String(text[snippetStart..<snippetEnd])
                        .replacingOccurrences(of: "\n", with: " ")
                    hits.append(.object([
                        "doc_id": .string(doc.id.uuidString),
                        "file_name": .string(doc.sourceFileName),
                        "page_number": .int(page.pageNumber),
                        "excerpt": .string(excerpt),
                    ]))
                    if hits.count >= 12 { break }
                    searchStart = range.upperBound
                }
                if hits.count >= 12 { break }
            }
            if hits.count >= 12 { break }
        }

        return .object([
            "query": .string(query),
            "match_count": .int(hits.count),
            "matches": .array(hits),
        ])
    }

    private func handleLookupWorkspaceEntities(args: AIJSONValue) -> AIJSONValue {
        guard let query = args["query"]?.stringValue.trimmedNonEmpty else {
            return .object(["error": .string("query 参数不能为空")])
        }
        let normalizedQueryDocket = Self.normalizedDocket(query)
        let personByID = Dictionary(appData.persons.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        // 1. 匹配人员库
        let matchedPersons: [AIJSONValue] = appData.persons
            .filter { $0.matches(query: query) }
            .prefix(8)
            .map { person in
                var obj: [String: AIJSONValue] = [
                    "person_id": .string(person.id.uuidString),
                    "name": .string(person.name),
                    "kind": .string(person.kind.rawValue),
                    "aliases": .array(person.aliases.map { .string($0) }),
                ]
                if let firm = person.lawFirm.trimmedNonEmpty {
                    obj["law_firm"] = .string(firm)
                }
                if let phone = person.phone.trimmedNonEmpty {
                    obj["phone"] = .string(phone)
                }
                return .object(obj)
            }

        let matchedPersonIDs = Set(appData.persons.filter { $0.matches(query: query) }.map(\.id))

        // 2. 匹配案件（名称、案号、档案号、法院、案由、所属项目、关联当事人）
        let matchedProjects: [AIJSONValue] = appData.projects
            .filter { project in
                if project.name.localizedCaseInsensitiveContains(query) { return true }
                if let archive = project.archiveNumber, archive.localizedCaseInsensitiveContains(query) { return true }
                if let cause = project.causeOfAction, cause.localizedCaseInsensitiveContains(query) { return true }
                if let biz = project.businessProject, biz.localizedCaseInsensitiveContains(query) { return true }
                if project.allCourts.contains(where: { $0.localizedCaseInsensitiveContains(query) }) { return true }
                if project.allCaseNumbers.contains(where: {
                    $0.localizedCaseInsensitiveContains(query)
                        || (!normalizedQueryDocket.isEmpty && Self.normalizedDocket($0).contains(normalizedQueryDocket))
                }) { return true }
                if project.parties.contains(where: { matchedPersonIDs.contains($0.personId) }) { return true }
                return false
            }
            .prefix(8)
            .map { project in
                let partySummaries = project.parties.compactMap { ref -> String? in
                    guard let name = personByID[ref.personId]?.name else { return nil }
                    let role = ref.role?.label ?? ""
                    return role.isEmpty ? name : "\(role):\(name)"
                }
                let upcomingNodes: [AIJSONValue] = appData.nodes
                    .filter { $0.projectID == project.id && !$0.status.isTerminal }
                    .sorted { $0.end < $1.end }
                    .prefix(5)
                    .map { node in
                        .object([
                            "node_id": .string(node.id.uuidString),
                            "title": .string(node.title),
                            "end": .string(XlsxReader.formatDateYMD(node.end)),
                            "deadline_kind": .string(node.deadlineKind.rawValue),
                        ])
                    }
                return .object([
                    "project_id": .string(project.id.uuidString),
                    "name": .string(project.name),
                    "case_numbers": .array(project.allCaseNumbers.map { .string($0) }),
                    "court": .string(project.effectiveCourt ?? ""),
                    "case_status": .string(project.caseStatus.rawValue),
                    "parties": .array(partySummaries.map { .string($0) }),
                    "active_nodes": .array(upcomingNodes),
                ])
            }

        return .object([
            "query": .string(query),
            "projects": .array(matchedProjects),
            "persons": .array(matchedPersons),
        ])
    }

    private func handleGetCaseRecentAudit(args: AIJSONValue) -> AIJSONValue {
        guard let rawID = args["project_id"]?.stringValue.trimmedNonEmpty,
              let projectID = UUID(uuidString: rawID) else {
            return .object(["error": .string("project_id 必须是合法 UUID")])
        }

        let recent = auditEntries
            .filter { !$0.isRedacted && $0.relatedProjectIDs.contains(projectID) }
            .sorted { lhs, rhs in
                if lhs.recordedAtEpochMillis != rhs.recordedAtEpochMillis {
                    return lhs.recordedAtEpochMillis > rhs.recordedAtEpochMillis
                }
                return lhs.sequence > rhs.sequence
            }
            .prefix(10)

        let items: [AIJSONValue] = recent.map { entry in
            let changedFields = entry.changes
                .flatMap(\.fieldChanges)
                .map(\.fieldLabel)
            var obj: [String: AIJSONValue] = [
                "sequence": .int(Int(entry.sequence)),
                "recorded_at": .string(XlsxReader.formatDateYMD(entry.recordedAt)),
                "actor": .string(entry.actor.displayName),
                "source": .string(entry.source.rawValue),
                "summary": .string(entry.summary),
                "changed_fields": .array(Array(Set(changedFields)).sorted().map { .string($0) }),
            ]
            if let delegated = entry.delegatedActor {
                obj["delegated_ai_role"] = .string(delegated.displayName)
                obj["delegated_model"] = .string(delegated.modelIdentifier)
            }
            return .object(obj)
        }

        return .object([
            "project_id": .string(projectID.uuidString),
            "entry_count": .int(items.count),
            "entries": .array(items),
        ])
    }

    private static func compactProjectSummary(
        _ project: Project,
        nodes: [Node],
        personNamesByID: [UUID: String],
        auditEntries: [AuditLogEntry]
    ) -> String {
        let dockets = project.allCaseNumbers.joined(separator: " / ")
        let partyNames = project.parties.compactMap { ref -> String? in
            guard let name = personNamesByID[ref.personId] else { return nil }
            return ref.role.map { "\($0.label):\(name)" } ?? name
        }.joined(separator: "、")
        let openNodes = nodes
            .filter { !$0.status.isTerminal }
            .sorted { $0.end < $1.end }
            .prefix(4)
            .map { "\($0.title)(\(XlsxReader.formatDateYMD($0.end)))" }
            .joined(separator: "；")
        let latestAudit = auditEntries
            .filter { !$0.isRedacted && $0.relatedProjectIDs.contains(project.id) }
            .sorted { $0.sequence > $1.sequence }
            .first
            .map { "\($0.summary)（\(XlsxReader.formatDateYMD($0.recordedAt))）" }

        var parts = [
            "- project_id=\(project.id.uuidString) | 名称=\(project.name)",
        ]
        if !dockets.isEmpty { parts.append("案号=\(dockets)") }
        if let court = project.effectiveCourt.trimmedNonEmpty { parts.append("法院=\(court)") }
        if !partyNames.isEmpty { parts.append("当事人=\(partyNames)") }
        if !openNodes.isEmpty { parts.append("在办节点=\(openNodes)") }
        if let latestAudit { parts.append("最近审计=\(latestAudit)") }
        return parts.joined(separator: " | ")
    }

    private static func normalizedDocket(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .replacingOccurrences(of: " ", with: "")
            .lowercased()
    }
}
