import Foundation

/// 列表视图导出 Excel 的纯逻辑：行数据组装（与列表视图同口径）与 XLSX 打包。
/// XLSX 本质是 ZIP + XML：用 Stored（不压缩）条目手写 ZIP，不引第三方依赖；
/// 工作表用 inlineStr 内联字符串，带冻结首行、自动筛选与列宽，Excel / WPS / Numbers 均可读。
enum NodeListExport {
    /// 中文表头，与列表视图呈现的字段一一对应。
    static let headers: [String] = [
        "案件名称", "案号", "节点标题", "类型", "状态", "开始日期", "截止日期",
        "期限性质", "剩余/逾期", "清单进度", "提醒数", "关联数", "文档数", "范围说明",
    ]

    static let columnWidths: [Double] = [30, 22, 32, 10, 10, 17, 17, 10, 12, 9, 7, 7, 7, 48]

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    static func formatDate(_ date: Date, includesTime: Bool) -> String {
        includesTime ? dateTimeFormatter.string(from: date) : dayFormatter.string(from: date)
    }

    /// 行组装：`groups` 必须已是列表视图当前筛选/排序后的分组（由视图层传入），
    /// 这里只负责逐节点摊平成表格行，口径与列表行（metaLine / 右侧徽标）一致。
    static func rows(
        groups: [(project: Project, nodes: [Node])],
        linkCounts: [UUID: Int],
        now: Date
    ) -> [[String]] {
        var result: [[String]] = []
        for group in groups {
            for node in group.nodes {
                result.append(row(
                    project: group.project,
                    node: node,
                    linkCount: linkCounts[node.id] ?? 0,
                    now: now
                ))
            }
        }
        return result
    }

    static func row(project: Project, node: Node, linkCount: Int, now: Date) -> [String] {
        let progress = node.checklistProgress
        let activeReminders = node.reminders.filter { !$0.isDismissed }.count
        let countdown: String
        if node.isOverdue(relativeTo: now) || !node.status.isTerminal {
            countdown = node.deadlineCountdownLabel(relativeTo: now)
        } else {
            countdown = node.status.label
        }
        return [
            project.name,
            project.caseNumber ?? "",
            node.title,
            node.kind.label,
            node.status.label,
            formatDate(node.start, includesTime: node.includesTime),
            formatDate(node.end, includesTime: node.includesTime),
            node.deadlineKind.label,
            countdown,
            progress.total > 0 ? "\(progress.done)/\(progress.total)" : "",
            activeReminders > 0 ? "\(activeReminders)" : "",
            linkCount > 0 ? "\(linkCount)" : "",
            (node.attachments.count + node.documentLinks.count) > 0
                ? "\(node.attachments.count + node.documentLinks.count)" : "",
            node.scopeSummary ?? "",
        ]
    }

    static func xlsxData(
        groups: [(project: Project, nodes: [Node])],
        linkCounts: [UUID: Int],
        now: Date,
        sheetName: String = "节点列表"
    ) -> Data {
        XlsxWriter.makeXLSX(
            sheetName: sheetName,
            headers: headers,
            rows: rows(groups: groups, linkCounts: linkCounts, now: now),
            columnWidths: columnWidths
        )
    }
}

// MARK: - 最小 XLSX 写入器

enum XlsxWriter {
    static func makeXLSX(
        sheetName: String,
        headers: [String],
        rows: [[String]],
        columnWidths: [Double]
    ) -> Data {
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="\(escapeXML(sheetName))" sheetId="1" r:id="rId1"/></sheets></workbook>
        """
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """
        let styles = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """

        var zip = ZipArchiveBuilder()
        zip.add(name: "[Content_Types].xml", content: Data(contentTypes.utf8))
        zip.add(name: "_rels/.rels", content: Data(rootRels.utf8))
        zip.add(name: "xl/workbook.xml", content: Data(workbook.utf8))
        zip.add(name: "xl/_rels/workbook.xml.rels", content: Data(workbookRels.utf8))
        zip.add(name: "xl/styles.xml", content: Data(styles.utf8))
        zip.add(name: "xl/worksheets/sheet1.xml", content: Data(
            worksheetXML(headers: headers, rows: rows, columnWidths: columnWidths).utf8
        ))
        return zip.finish()
    }

    private static func worksheetXML(headers: [String], rows: [[String]], columnWidths: [Double]) -> String {
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        xml += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        xml += "<sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/><selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/></sheetView></sheetViews>"
        if !columnWidths.isEmpty {
            xml += "<cols>"
            for (index, width) in columnWidths.enumerated() {
                xml += "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(width)\" customWidth=\"1\"/>"
            }
            xml += "</cols>"
        }
        xml += "<sheetData>"
        xml += rowXML(rowIndex: 1, values: headers, isHeader: true)
        for (offset, row) in rows.enumerated() {
            xml += rowXML(rowIndex: offset + 2, values: row, isHeader: false)
        }
        xml += "</sheetData>"
        xml += "<autoFilter ref=\"A1:\(columnLetters(headers.count))\(rows.count + 1)\"/>"
        xml += "</worksheet>"
        return xml
    }

    private static func rowXML(rowIndex: Int, values: [String], isHeader: Bool) -> String {
        var xml = "<row r=\"\(rowIndex)\">"
        for (colIndex, value) in values.enumerated() {
            let ref = "\(columnLetters(colIndex + 1))\(rowIndex)"
            let style = isHeader ? " s=\"1\"" : ""
            if value.isEmpty {
                xml += "<c r=\"\(ref)\"\(style)/>"
            } else {
                xml += "<c r=\"\(ref)\" t=\"inlineStr\"\(style)><is><t xml:space=\"preserve\">\(escapeXML(value))</t></is></c>"
            }
        }
        xml += "</row>"
        return xml
    }

    /// 1 → A，26 → Z，27 → AA。
    static func columnLetters(_ index: Int) -> String {
        var n = index
        var letters = ""
        while n > 0 {
            let remainder = (n - 1) % 26
            letters = String(UnicodeScalar(65 + remainder)!) + letters
            n = (n - 1) / 26
        }
        return letters
    }

    static func escapeXML(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": result += "&amp;"
            case "<": result += "&lt;"
            case ">": result += "&gt;"
            case "\"": result += "&quot;"
            case "'": result += "&apos;"
            default:
                // XML 1.0 不允许的控制字符（\t \n \r 除外）直接剔除，避免整表损坏。
                if scalar.value < 0x20, scalar.value != 0x09, scalar.value != 0x0A, scalar.value != 0x0D {
                    continue
                }
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

// MARK: - 最小 ZIP 打包（Stored 不压缩）

/// ZIP 容器：本地文件头 + 中央目录 + 结束记录；条目用 Stored 方式原样存放。
struct ZipArchiveBuilder {
    private var entries: [(name: String, size: Int, crc: UInt32, offset: Int)] = []
    private var body = Data()

    mutating func add(name: String, content: Data) {
        let nameData = Data(name.utf8)
        let crc = CRC32.checksum(content)
        let offset = body.count
        appendUInt32(0x0403_4B50, to: &body) // 本地文件头签名 PK\3\4
        appendUInt16(20, to: &body)          // 解压所需版本
        appendUInt16(0x0800, to: &body)      // 通用标志：文件名 UTF-8
        appendUInt16(0, to: &body)           // 压缩方法 0 = Stored
        appendUInt16(0, to: &body)           // 修改时间
        appendUInt16(0x21, to: &body)        // 修改日期（1980-01-01）
        appendUInt32(crc, to: &body)
        appendUInt32(UInt32(content.count), to: &body)
        appendUInt32(UInt32(content.count), to: &body)
        appendUInt16(UInt16(nameData.count), to: &body)
        appendUInt16(0, to: &body)           // 扩展字段长度
        body.append(nameData)
        body.append(content)
        entries.append((name: name, size: content.count, crc: crc, offset: offset))
    }

    func finish() -> Data {
        var out = body
        let centralStart = out.count
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            appendUInt32(0x0201_4B50, to: &out) // 中央目录签名 PK\1\2
            appendUInt16(20, to: &out)         // 制作版本
            appendUInt16(20, to: &out)         // 解压所需版本
            appendUInt16(0x0800, to: &out)
            appendUInt16(0, to: &out)
            appendUInt16(0, to: &out)
            appendUInt16(0x21, to: &out)
            appendUInt32(entry.crc, to: &out)
            appendUInt32(UInt32(entry.size), to: &out)
            appendUInt32(UInt32(entry.size), to: &out)
            appendUInt16(UInt16(nameData.count), to: &out)
            appendUInt16(0, to: &out) // 扩展长度
            appendUInt16(0, to: &out) // 注释长度
            appendUInt16(0, to: &out) // 起始磁盘号
            appendUInt16(0, to: &out) // 内部属性
            appendUInt32(0, to: &out) // 外部属性
            appendUInt32(UInt32(entry.offset), to: &out)
            out.append(nameData)
        }
        let centralSize = out.count - centralStart
        appendUInt32(0x0605_4B50, to: &out) // 结束记录签名 PK\5\6
        appendUInt16(0, to: &out)
        appendUInt16(0, to: &out)
        appendUInt16(UInt16(entries.count), to: &out)
        appendUInt16(UInt16(entries.count), to: &out)
        appendUInt32(UInt32(centralSize), to: &out)
        appendUInt32(UInt32(centralStart), to: &out)
        appendUInt16(0, to: &out)
        return out
    }

    private func appendUInt16(_ value: UInt16, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }

    private func appendUInt32(_ value: UInt32, to data: inout Data) {
        var little = value.littleEndian
        withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { index in
        var c = UInt32(index)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - 多工作表台账写入器（附加能力，不改变上方节点列表导出行为）

enum XlsxCellValue: Equatable {
    case text(String)
    case integer(Int)
    case dateSerial(Int)
}

struct XlsxSheetSpec {
    let name: String
    let headers: [String]
    let rows: [[XlsxCellValue]]
    let columnWidths: [Double]
    var freezeTopRow: Bool = true
    var autoFilter: Bool = true
    /// 数据行的 1-based 行号（表头为 1），用于写入 `<row hidden="1">`。
    var hiddenRowNumbers: Set<Int> = []
}

extension XlsxWriter {
    private static let multiSheetStyles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FFF2F4F7"/><bgColor indexed="64"/></patternFill></fill></fills><borders count="2"><border/><border><bottom style="thin"><color auto="1"/></bottom></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="4"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf><xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center" wrapText="1"/></xf><xf numFmtId="14" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment vertical="center" wrapText="1"/></xf><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0" applyAlignment="1"><alignment horizontal="center" vertical="center"/></xf></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
    """

    static func makeMultiSheetXLSX(sheets: [XlsxSheetSpec]) -> Data {
        let effectiveSheets = sheets.isEmpty
            ? [XlsxSheetSpec(name: "Sheet1", headers: [], rows: [], columnWidths: [])]
            : sheets

        let sheetOverrides = effectiveSheets.enumerated().map { index, _ in
            "<Override PartName=\"/xl/worksheets/sheet\(index + 1).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }.joined()
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>\(sheetOverrides)<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
        """
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
        """
        let sheetEntries = effectiveSheets.enumerated().map { index, sheet in
            "<sheet name=\"\(escapeXML(sanitizedSheetName(sheet.name, fallbackIndex: index + 1)))\" sheetId=\"\(index + 1)\" r:id=\"rId\(index + 1)\"/>"
        }.joined()
        let workbook = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>\(sheetEntries)</sheets></workbook>
        """
        let sheetRelationships = effectiveSheets.enumerated().map { index, _ in
            "<Relationship Id=\"rId\(index + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(index + 1).xml\"/>"
        }.joined()
        let stylesRelationshipID = effectiveSheets.count + 1
        let workbookRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">\(sheetRelationships)<Relationship Id="rId\(stylesRelationshipID)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
        """

        var zip = ZipArchiveBuilder()
        zip.add(name: "[Content_Types].xml", content: Data(contentTypes.utf8))
        zip.add(name: "_rels/.rels", content: Data(rootRels.utf8))
        zip.add(name: "xl/workbook.xml", content: Data(workbook.utf8))
        zip.add(name: "xl/_rels/workbook.xml.rels", content: Data(workbookRels.utf8))
        zip.add(name: "xl/styles.xml", content: Data(multiSheetStyles.utf8))
        for (index, sheet) in effectiveSheets.enumerated() {
            zip.add(
                name: "xl/worksheets/sheet\(index + 1).xml",
                content: Data(multiSheetWorksheetXML(sheet).utf8)
            )
        }
        return zip.finish()
    }

    private static func sanitizedSheetName(_ raw: String, fallbackIndex: Int) -> String {
        let forbidden = CharacterSet(charactersIn: ":\\/?*[]")
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = cleaned.isEmpty ? "Sheet\(fallbackIndex)" : cleaned
        return String(base.prefix(31))
    }

    private static func multiSheetWorksheetXML(_ sheet: XlsxSheetSpec) -> String {
        let lastColumn = columnLetters(max(sheet.headers.count, 1))
        let lastRow = sheet.rows.count + 1
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        xml += "<worksheet xmlns=\"http://schemas.openxmlformats.org/spreadsheetml/2006/main\">"
        xml += "<dimension ref=\"A1:\(lastColumn)\(lastRow)\"/>"
        xml += "<sheetViews><sheetView workbookViewId=\"0\">"
        if sheet.freezeTopRow {
            xml += "<pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/>"
            xml += "<selection pane=\"bottomLeft\" activeCell=\"A2\" sqref=\"A2\"/>"
        }
        xml += "</sheetView></sheetViews>"
        if !sheet.columnWidths.isEmpty {
            xml += "<cols>"
            for (index, width) in sheet.columnWidths.enumerated() {
                xml += "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(width)\" customWidth=\"1\"/>"
            }
            xml += "</cols>"
        }
        xml += "<sheetData>"
        xml += multiSheetRowXML(
            rowIndex: 1,
            values: sheet.headers.map { .text($0) },
            isHeader: true,
            isHidden: false
        )
        for (offset, row) in sheet.rows.enumerated() {
            let rowIndex = offset + 2
            xml += multiSheetRowXML(
                rowIndex: rowIndex,
                values: row,
                isHeader: false,
                isHidden: sheet.hiddenRowNumbers.contains(rowIndex)
            )
        }
        xml += "</sheetData>"
        if sheet.autoFilter, !sheet.headers.isEmpty {
            xml += "<autoFilter ref=\"A1:\(lastColumn)\(lastRow)\"/>"
        }
        xml += "</worksheet>"
        return xml
    }

    private static func multiSheetRowXML(
        rowIndex: Int,
        values: [XlsxCellValue],
        isHeader: Bool,
        isHidden: Bool
    ) -> String {
        var xml = "<row r=\"\(rowIndex)\""
        if isHeader {
            xml += " ht=\"28\" customHeight=\"1\""
        }
        if isHidden {
            xml += " hidden=\"1\""
        }
        xml += ">"
        for (index, value) in values.enumerated() {
            let reference = "\(columnLetters(index + 1))\(rowIndex)"
            switch value {
            case .text(let text):
                let style = isHeader ? "1" : "0"
                if text.isEmpty {
                    xml += "<c r=\"\(reference)\" s=\"\(style)\"/>"
                } else {
                    xml += "<c r=\"\(reference)\" s=\"\(style)\" t=\"inlineStr\"><is><t xml:space=\"preserve\">\(escapeXML(text))</t></is></c>"
                }
            case .integer(let number):
                xml += "<c r=\"\(reference)\" s=\"3\"><v>\(number)</v></c>"
            case .dateSerial(let serial):
                xml += "<c r=\"\(reference)\" s=\"2\"><v>\(serial)</v></c>"
            }
        }
        xml += "</row>"
        return xml
    }
}
