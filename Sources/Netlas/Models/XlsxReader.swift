import Foundation
import Compression

/// 零依赖 XLSX 读取器：ZIP（Stored / Deflate）→ workbook / rels / sharedStrings / worksheet XML。
/// 失败一律抛类型化错误，不崩溃、不强制解包。
enum XlsxReadError: Error, Equatable, LocalizedError {
    case invalidZip
    case unsupportedCompression(UInt16)
    case corruptEntry(String)
    case missingWorkbook
    case xmlParseFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidZip:
            return "不是有效的 .xlsx / ZIP 文件"
        case .unsupportedCompression(let method):
            return "不支持的 ZIP 压缩方式：\(method)"
        case .corruptEntry(let name):
            return "ZIP 条目损坏：\(name)"
        case .missingWorkbook:
            return "缺少 xl/workbook.xml"
        case .xmlParseFailed(let detail):
            return "XML 解析失败：\(detail)"
        }
    }
}

/// 读取 ZIP 容器中的所有条目（路径去掉前导 `/`），支持 Stored 与 RFC-1951 Deflate。
enum ZipArchiveReader {
    static func extractEntries(from data: Data) throws -> [String: Data] {
        guard data.count >= 22 else { throw XlsxReadError.invalidZip }
        guard let eocdOffset = findEndOfCentralDirectory(in: data) else {
            throw XlsxReadError.invalidZip
        }
        guard let entryCount = readUInt16(data, at: eocdOffset + 10),
              let centralOffset = readUInt32(data, at: eocdOffset + 16) else {
            throw XlsxReadError.invalidZip
        }
        guard centralOffset < UInt32(data.count) else { throw XlsxReadError.invalidZip }

        var entries: [String: Data] = [:]
        var offset = Int(centralOffset)
        for _ in 0..<Int(entryCount) {
            guard let signature = readUInt32(data, at: offset), signature == 0x0201_4B50 else {
                throw XlsxReadError.invalidZip
            }
            guard let method = readUInt16(data, at: offset + 10),
                  let compressedSize = readUInt32(data, at: offset + 20),
                  let nameLength = readUInt16(data, at: offset + 28),
                  let extraLength = readUInt16(data, at: offset + 30),
                  let commentLength = readUInt16(data, at: offset + 32),
                  let localOffset = readUInt32(data, at: offset + 42) else {
                throw XlsxReadError.invalidZip
            }

            let nameStart = offset + 46
            let nameEnd = nameStart + Int(nameLength)
            guard nameEnd <= data.count else { throw XlsxReadError.invalidZip }
            let nameData = data.subdata(in: nameStart..<nameEnd)
            let name = normalizedEntryName(
                String(data: nameData, encoding: .utf8) ?? String(decoding: nameData, as: UTF8.self)
            )

            guard Int(localOffset) < data.count,
                  let localSignature = readUInt32(data, at: Int(localOffset)),
                  localSignature == 0x0403_4B50,
                  let localNameLength = readUInt16(data, at: Int(localOffset) + 26),
                  let localExtraLength = readUInt16(data, at: Int(localOffset) + 28) else {
                throw XlsxReadError.invalidZip
            }
            let payloadStart = Int(localOffset) + 30 + Int(localNameLength) + Int(localExtraLength)
            let payloadEnd = payloadStart + Int(compressedSize)
            guard payloadStart <= payloadEnd, payloadEnd <= data.count else {
                throw XlsxReadError.corruptEntry(name)
            }
            let payload = data.subdata(in: payloadStart..<payloadEnd)

            switch method {
            case 0:
                entries[name] = payload
            case 8:
                entries[name] = try inflateRawDeflate(payload)
            default:
                throw XlsxReadError.unsupportedCompression(method)
            }

            offset = nameEnd + Int(extraLength) + Int(commentLength)
        }
        return entries
    }

    // MARK: - ZIP primitives

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        let lowerBound = max(0, data.count - 65_557)
        guard data.count >= 4, lowerBound <= data.count - 4 else { return nil }
        var offset = data.count - 4
        while offset >= lowerBound {
            if let signature = readUInt32(data, at: offset), signature == 0x0605_4B50 {
                if let commentLength = readUInt16(data, at: offset + 20),
                   offset + 22 + Int(commentLength) <= data.count {
                    return offset
                }
            }
            offset -= 1
        }
        return nil
    }

    private static func normalizedEntryName(_ raw: String) -> String {
        var name = raw.replacingOccurrences(of: "\\", with: "/")
        while name.hasPrefix("/") { name.removeFirst() }
        return name
    }

    private static func readUInt16(_ data: Data, at offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        let index = data.startIndex + offset
        return UInt16(data[index]) | (UInt16(data[index + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        let index = data.startIndex + offset
        return UInt32(data[index])
            | (UInt32(data[index + 1]) << 8)
            | (UInt32(data[index + 2]) << 16)
            | (UInt32(data[index + 3]) << 24)
    }

    /// Compression 框架的 COMPRESSION_ZLIB 可直接解码 ZIP 的 raw RFC-1951 deflate 流。
    private static func inflateRawDeflate(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }

        let chunkSize = 64 * 1024
        let maxInflatedBytes = 64 * 1024 * 1024
        let dummy = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        let outputBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
        defer {
            outputBuffer.deallocate()
        }

        var stream = compression_stream(
            dst_ptr: dummy,
            dst_size: 0,
            src_ptr: UnsafePointer<UInt8>(dummy),
            src_size: 0,
            state: nil
        )
        let initStatus = compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB)
        dummy.deallocate()
        guard initStatus == COMPRESSION_STATUS_OK else {
            throw XlsxReadError.invalidZip
        }
        defer { compression_stream_destroy(&stream) }

        var output = Data()
        output.reserveCapacity(min(max(input.count * 4, 1024), 8 * 1024 * 1024))
        var finished = false

        try input.withUnsafeBytes { rawBuffer in
            guard let source = rawBuffer.bindMemory(to: UInt8.self).baseAddress else {
                throw XlsxReadError.invalidZip
            }
            stream.src_ptr = source
            stream.src_size = input.count

            repeat {
                stream.dst_ptr = outputBuffer
                stream.dst_size = chunkSize
                let status = compression_stream_process(
                    &stream,
                    Int32(COMPRESSION_STREAM_FINALIZE.rawValue)
                )
                let produced = chunkSize - stream.dst_size
                if produced > 0 {
                    if output.count + produced > maxInflatedBytes {
                        throw XlsxReadError.corruptEntry("inflated-size-limit")
                    }
                    output.append(outputBuffer, count: produced)
                }
                switch status {
                case COMPRESSION_STATUS_END:
                    finished = true
                case COMPRESSION_STATUS_OK:
                    if produced == 0 {
                        throw XlsxReadError.invalidZip
                    }
                default:
                    throw XlsxReadError.invalidZip
                }
            } while !finished
        }
        return output
    }
}

// MARK: - Public workbook model

struct XlsxCell: Equatable, Sendable {
    let column: String
    let value: String
    let type: String?
    let styleIndex: Int?
    var redHighlights: [String]

    init(
        column: String,
        value: String,
        type: String? = nil,
        styleIndex: Int? = nil,
        redHighlights: [String] = []
    ) {
        self.column = column
        self.value = value
        self.type = type
        self.styleIndex = styleIndex
        self.redHighlights = redHighlights
    }
}

struct XlsxRow: Equatable, Sendable {
    let rowNumber: Int
    let cells: [String: XlsxCell]
    let isHidden: Bool

    init(rowNumber: Int, cells: [String: XlsxCell], isHidden: Bool = false) {
        self.rowNumber = rowNumber
        self.cells = cells
        self.isHidden = isHidden
    }

    func text(_ column: String) -> String {
        cells[column]?.value ?? ""
    }

    func redHighlights(_ column: String) -> [String] {
        cells[column]?.redHighlights ?? []
    }
}

struct XlsxSheet: Equatable, Sendable {
    let name: String
    let rows: [XlsxRow]
}

struct XlsxWorkbook: Equatable, Sendable {
    let sheets: [XlsxSheet]
}

enum XlsxReader {
    static func read(data: Data) throws -> XlsxWorkbook {
        let entries = try ZipArchiveReader.extractEntries(from: data)
        guard let workbookData = entries["xl/workbook.xml"] else {
            throw XlsxReadError.missingWorkbook
        }

        let sheetsAndRelations = try parseWorkbook(workbookData)
        let relationships: [String: String]
        if let relationshipsData = entries["xl/_rels/workbook.xml.rels"] {
            relationships = try parseRelationships(relationshipsData)
        } else {
            relationships = [:]
        }
        let sharedStrings: [SharedStringEntry]
        if let sharedStringsData = entries["xl/sharedStrings.xml"] {
            sharedStrings = try parseSharedStrings(sharedStringsData)
        } else {
            sharedStrings = []
        }

        var sheets: [XlsxSheet] = []
        for descriptor in sheetsAndRelations {
            guard let target = relationships[descriptor.relationshipID] else { continue }
            let path = normalizedWorkbookTarget(target)
            guard let worksheetData = entries[path] else {
                throw XlsxReadError.missingWorkbook
            }
            sheets.append(try parseWorksheet(worksheetData, name: descriptor.name, sharedStrings: sharedStrings))
        }
        guard !sheets.isEmpty else { throw XlsxReadError.missingWorkbook }
        return XlsxWorkbook(sheets: sheets)
    }

    /// 判断 6 位 RGB 或 8 位 ARGB 十六进制色值是否为高红低绿蓝（红字标红高亮，忽略单元格填充色）。
    static func isRedColorHex(_ raw: String) -> Bool {
        var hex = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6 || hex.count == 8 else { return false }
        let rgbPart = hex.count == 8 ? String(hex.dropFirst(2)) : hex
        guard let value = UInt32(rgbPart, radix: 16) else { return false }
        let r = (value >> 16) & 0xFF
        let g = (value >> 8) & 0xFF
        let b = value & 0xFF
        return r >= 0xB0 && g <= 0x40 && b <= 0x40
    }

    // MARK: - Workbook / relationships

    private static func parseWorkbook(_ data: Data) throws -> [XlsxReaderSheetDescriptor] {
        let delegate = WorkbookXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()
        if let message = delegate.failureMessage {
            throw XlsxReadError.xmlParseFailed(message)
        }
        guard ok else {
            throw XlsxReadError.xmlParseFailed("workbook.xml")
        }
        return delegate.sheets
    }

    private static func parseRelationships(_ data: Data) throws -> [String: String] {
        let delegate = RelationshipsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()
        if let message = delegate.failureMessage {
            throw XlsxReadError.xmlParseFailed(message)
        }
        guard ok else {
            throw XlsxReadError.xmlParseFailed("workbook.xml.rels")
        }
        return delegate.targets
    }

    private static func parseSharedStrings(_ data: Data) throws -> [SharedStringEntry] {
        let delegate = SharedStringsXMLDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()
        if let message = delegate.failureMessage {
            throw XlsxReadError.xmlParseFailed(message)
        }
        guard ok else {
            throw XlsxReadError.xmlParseFailed("sharedStrings.xml")
        }
        return delegate.entries
    }

    private static func normalizedWorkbookTarget(_ target: String) -> String {
        var path = target.replacingOccurrences(of: "\\", with: "/")
        if path.hasPrefix("/") {
            while path.hasPrefix("/") { path.removeFirst() }
            return path
        }
        if path.hasPrefix("xl/") { return path }
        return "xl/" + path
    }

    // MARK: - Worksheet

    private static func parseWorksheet(
        _ data: Data,
        name: String,
        sharedStrings: [SharedStringEntry]
    ) throws -> XlsxSheet {
        let delegate = WorksheetXMLDelegate(sharedStrings: sharedStrings)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        let ok = parser.parse()
        if let message = delegate.failureMessage {
            throw XlsxReadError.xmlParseFailed(message)
        }
        guard ok else {
            throw XlsxReadError.xmlParseFailed("sheet \(name)")
        }
        return XlsxSheet(name: name, rows: delegate.rows)
    }

    static func columnName(for index: Int) -> String {
        var value = max(index, 1)
        var letters = ""
        while value > 0 {
            let remainder = (value - 1) % 26
            if let scalar = UnicodeScalar(65 + remainder) {
                letters = String(scalar) + letters
            }
            value = (value - 1) / 26
        }
        return letters
    }

    // MARK: - Excel dates

    static func dateFromExcelSerial(_ serial: Double, calendar: Calendar = .current) -> Date? {
        guard serial.isFinite, serial >= 1, serial <= 100_000 else { return nil }
        let wholeDays = Int(floor(serial))
        let dayOffset: Int
        if wholeDays < 60 {
            dayOffset = wholeDays + 1
        } else {
            dayOffset = wholeDays
        }
        let civil = civilFromDays(daysFromCivil(year: 1899, month: 12, day: 30) + dayOffset)
        return calendar.date(from: DateComponents(year: civil.year, month: civil.month, day: civil.day))
    }

    static func excelSerial(from date: Date, calendar: Calendar = .current) -> Int {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return 0
        }
        var serial = daysFromCivil(year: year, month: month, day: day)
            - daysFromCivil(year: 1899, month: 12, day: 30)
        if year == 1900, month <= 2 {
            serial -= 1
        }
        return serial
    }

    // MARK: - Civil calendar arithmetic (Howard Hinnant algorithms)

    private static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        var y = year
        let m = month
        y -= m <= 2 ? 1 : 0
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    private static func civilFromDays(_ days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let year = yearOfEra + era * 400
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthPrime + 2) / 5 + 1
        let month = monthPrime + (monthPrime < 10 ? 3 : -9)
        return (year + (month <= 2 ? 1 : 0), month, day)
    }

    static func formatDateYMD(_ date: Date, calendar: Calendar = .current) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = components.year, let month = components.month, let day = components.day else {
            return ""
        }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    static func parseDateYMD(_ raw: String, calendar: Calendar = .current) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(whereSeparator: { $0 == "-" || $0 == "/" })
        guard parts.count == 3,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]) else {
            return nil
        }
        guard (1900...2100).contains(year), (1...12).contains(month), (1...31).contains(day) else {
            return nil
        }
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return calendar.startOfDay(for: date)
    }
}

// MARK: - XMLParser delegates

private final class WorkbookXMLDelegate: NSObject, XMLParserDelegate {
    var sheets: [XlsxReaderSheetDescriptor] = []
    var failureMessage: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "sheet" || qName == "sheet" else { return }
        let name = attributeDict["name"] ?? ""
        let relationshipID = attributeDict["r:id"]
            ?? attributeDict["id"]
            ?? attributeDict["relationshipId"]
            ?? ""
        if !name.isEmpty, !relationshipID.isEmpty {
            sheets.append(XlsxReaderSheetDescriptor(name: name, relationshipID: relationshipID))
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failureMessage = parseError.localizedDescription
    }
}

private struct XlsxReaderSheetDescriptor {
    let name: String
    let relationshipID: String
}

private final class RelationshipsXMLDelegate: NSObject, XMLParserDelegate {
    var targets: [String: String] = [:]
    var failureMessage: String?

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "Relationship" || qName == "Relationship" else { return }
        guard let id = attributeDict["Id"] ?? attributeDict["id"],
              let target = attributeDict["Target"] ?? attributeDict["target"] else { return }
        targets[id] = target
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failureMessage = parseError.localizedDescription
    }
}

private struct SharedStringEntry {
    let text: String
    let redHighlights: [String]
}

private final class SharedStringsXMLDelegate: NSObject, XMLParserDelegate {
    var entries: [SharedStringEntry] = []
    var failureMessage: String?

    private var current = ""
    private var currentRedHighlights: [String] = []
    private var currentRedBuffer = ""
    private var insideSharedString = false
    private var insidePhoneticRun = false
    private var insideRun = false
    private var insideRunProps = false
    private var currentRunIsRed = false
    private var insideText = false

    private func flushRedBuffer() {
        let trimmed = currentRedBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            currentRedHighlights.append(trimmed)
        }
        currentRedBuffer = ""
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "si":
            current = ""
            currentRedHighlights = []
            currentRedBuffer = ""
            insideSharedString = true
            insideRun = false
            insideRunProps = false
            currentRunIsRed = false
        case "rPh":
            insidePhoneticRun = true
        case "r":
            if insideSharedString, !insidePhoneticRun {
                insideRun = true
                insideRunProps = false
                currentRunIsRed = false
            }
        case "rPr":
            if insideRun, !insidePhoneticRun {
                insideRunProps = true
            }
        case "color":
            if insideRunProps, !insidePhoneticRun, let rgb = attributeDict["rgb"] {
                if XlsxReader.isRedColorHex(rgb) {
                    currentRunIsRed = true
                }
            }
        case "t":
            if insideSharedString, !insidePhoneticRun {
                if insideRun, !currentRunIsRed, !currentRedBuffer.isEmpty {
                    flushRedBuffer()
                }
                insideText = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideSharedString, insideText, !insidePhoneticRun {
            current += string
            if insideRun, currentRunIsRed {
                currentRedBuffer += string
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "t":
            insideText = false
        case "rPr":
            insideRunProps = false
        case "r":
            if insideRun {
                if !currentRunIsRed {
                    flushRedBuffer()
                }
                insideRun = false
                insideRunProps = false
                currentRunIsRed = false
            }
        case "rPh":
            insidePhoneticRun = false
        case "si":
            flushRedBuffer()
            entries.append(SharedStringEntry(text: current, redHighlights: currentRedHighlights))
            current = ""
            currentRedHighlights = []
            insideSharedString = false
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        failureMessage = parseError.localizedDescription
    }
}

private final class WorksheetXMLDelegate: NSObject, XMLParserDelegate {
    let sharedStrings: [SharedStringEntry]
    var rows: [XlsxRow] = []
    var failureMessage: String?

    private var currentRowNumber = 0
    private var currentCells: [String: XlsxCell] = [:]
    private var currentCellColumn: String?
    private var currentCellType: String?
    private var currentCellStyle: Int?
    private var currentCellValue = ""
    private var currentInlineRedHighlights: [String] = []
    private var currentInlineRedBuffer = ""
    private var currentCellIndex = 0
    private var insideValue = false
    private var insideInlineString = false
    private var insideInlinePhoneticRun = false
    private var insideInlineRun = false
    private var insideInlineRunProps = false
    private var currentInlineRunIsRed = false
    private var insideInlineText = false
    private var currentRowHidden = false

    init(sharedStrings: [SharedStringEntry]) {
        self.sharedStrings = sharedStrings
    }

    private func flushInlineRedBuffer() {
        let trimmed = currentInlineRedBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            currentInlineRedHighlights.append(trimmed)
        }
        currentInlineRedBuffer = ""
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "row":
            let parsedRow = attributeDict["r"].flatMap(Int.init)
            currentRowNumber = parsedRow ?? (currentRowNumber + 1)
            currentCells = [:]
            currentCellIndex = 0
            let hiddenAttr = attributeDict["hidden"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            currentRowHidden = hiddenAttr == "1" || hiddenAttr == "true"
        case "c":
            currentCellIndex += 1
            let reference = attributeDict["r"] ?? ""
            currentCellColumn = columnPart(of: reference) ?? XlsxReader.columnName(for: currentCellIndex)
            currentCellType = attributeDict["t"]
            currentCellStyle = attributeDict["s"].flatMap(Int.init)
            currentCellValue = ""
            currentInlineRedHighlights = []
            currentInlineRedBuffer = ""
        case "v":
            insideValue = true
        case "is":
            insideInlineString = true
            insideInlinePhoneticRun = false
            insideInlineRun = false
            insideInlineRunProps = false
            currentInlineRunIsRed = false
            currentInlineRedHighlights = []
            currentInlineRedBuffer = ""
        case "rPh":
            if insideInlineString { insideInlinePhoneticRun = true }
        case "r":
            if insideInlineString, !insideInlinePhoneticRun {
                insideInlineRun = true
                insideInlineRunProps = false
                currentInlineRunIsRed = false
            }
        case "rPr":
            if insideInlineRun, !insideInlinePhoneticRun {
                insideInlineRunProps = true
            }
        case "color":
            if insideInlineRunProps, !insideInlinePhoneticRun, let rgb = attributeDict["rgb"] {
                if XlsxReader.isRedColorHex(rgb) {
                    currentInlineRunIsRed = true
                }
            }
        case "t":
            if insideInlineString, !insideInlinePhoneticRun {
                if insideInlineRun, !currentInlineRunIsRed, !currentInlineRedBuffer.isEmpty {
                    flushInlineRedBuffer()
                }
                insideInlineText = true
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideValue {
            currentCellValue += string
        } else if insideInlineText, !insideInlinePhoneticRun {
            currentCellValue += string
            if insideInlineRun, currentInlineRunIsRed {
                currentInlineRedBuffer += string
            }
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        switch elementName {
        case "v":
            insideValue = false
        case "t":
            insideInlineText = false
        case "rPr":
            insideInlineRunProps = false
        case "r":
            if insideInlineRun {
                if !currentInlineRunIsRed {
                    flushInlineRedBuffer()
                }
                insideInlineRun = false
                insideInlineRunProps = false
                currentInlineRunIsRed = false
            }
        case "rPh":
            insideInlinePhoneticRun = false
        case "is":
            flushInlineRedBuffer()
            insideInlineString = false
            insideInlinePhoneticRun = false
        case "c":
            if let column = currentCellColumn {
                var value = currentCellValue
                var redHighlights = currentInlineRedHighlights
                if currentCellType == "s" {
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        if let index = Int(trimmed), sharedStrings.indices.contains(index) {
                            value = sharedStrings[index].text
                            redHighlights = sharedStrings[index].redHighlights
                        } else {
                            failureMessage = "sharedString 索引越界：\(trimmed)"
                            parser.abortParsing()
                            return
                        }
                    }
                }
                currentCells[column] = XlsxCell(
                    column: column,
                    value: value,
                    type: currentCellType,
                    styleIndex: currentCellStyle,
                    redHighlights: redHighlights
                )
            }
            currentCellColumn = nil
            currentCellType = nil
            currentCellStyle = nil
            currentCellValue = ""
            currentInlineRedHighlights = []
            currentInlineRedBuffer = ""
        case "row":
            if currentRowNumber > 0 {
                rows.append(XlsxRow(
                    rowNumber: currentRowNumber,
                    cells: currentCells,
                    isHidden: currentRowHidden
                ))
            }
            currentCells = [:]
            currentRowHidden = false
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
        if failureMessage == nil {
            failureMessage = parseError.localizedDescription
        }
    }

    private func columnPart(of reference: String) -> String? {
        let letters = reference.prefix { $0.isLetter }
        return letters.isEmpty ? nil : String(letters).uppercased()
    }
}
