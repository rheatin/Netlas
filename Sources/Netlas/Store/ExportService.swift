import AppKit
import Foundation
import UniformTypeIdentifiers

/// 数据备份与日历导出的唯一副作用边界。
enum ExportService {
    private static let utcCalendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    private static let dateOnlyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd"
        return formatter
    }()

    private static let dateTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    private static let stampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return formatter
    }()

    // MARK: - Pure ICS generation

    static func generateICS(nodes: [Node], projects: [Project]) -> String {
        let projectByID = Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
        let now = stampFormatter.string(from: Date())
        let included = nodes
            .filter {
                !$0.status.isTerminal
                    && !(projectByID[$0.projectID]?.isArchived ?? false)
                    && ($0.deadlineKind == .statutory || $0.includesTime)
            }
            .sorted { ($0.start, $0.title) < ($1.start, $1.title) }

        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Netlas//Netlas Deadline Export//ZH",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            "X-WR-CALNAME:Netlas 重要期限",
        ]

        for node in included {
            let project = projectByID[node.projectID]
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(node.id.uuidString)@netlas.local")
            lines.append("DTSTAMP:\(now)")

            if node.includesTime {
                lines.append("DTSTART:\(dateTimeFormatter.string(from: node.start))")
                let end = node.end > node.start ? node.end : node.start.addingTimeInterval(1800)
                lines.append("DTEND:\(dateTimeFormatter.string(from: end))")
            } else {
                lines.append("DTSTART;VALUE=DATE:\(dateOnlyFormatter.string(from: node.start))")
                let nextDay = utcCalendar.date(byAdding: .day, value: 1, to: node.start) ?? node.start
                lines.append("DTEND;VALUE=DATE:\(dateOnlyFormatter.string(from: nextDay))")
            }

            let deadlineLabel = node.deadlineKind == .statutory ? "硬死线" : "计划"
            lines.append("SUMMARY:\(escape("【\(deadlineLabel)】\(node.title)"))")
            var descriptionParts: [String] = []
            if let project {
                descriptionParts.append(project.name)
                if let caseNumber = project.caseNumber, !caseNumber.isEmpty {
                    descriptionParts.append(caseNumber)
                }
            }
            if let scope = node.scopeSummary, !scope.isEmpty {
                descriptionParts.append(scope)
            }
            if !descriptionParts.isEmpty {
                lines.append("DESCRIPTION:\(escape(descriptionParts.joined(separator: " · ")))")
            }
            if let project {
                lines.append("CATEGORIES:\(escape(project.name))")
            }
            lines.append("STATUS:CONFIRMED")
            if node.deadlineKind == .statutory {
                lines.append("X-NETLAS-DEADLINE:STATUTORY")
            }
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    // MARK: - AppKit panels

    @MainActor
    static func exportBackupJSON(_ data: AppData) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出 Netlas JSON 备份"
        panel.nameFieldStringValue = "Netlas-备份-\(dateOnlyFormatter.string(from: Date())).json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }

        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(data).write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    @MainActor
    static func importBackupJSON() -> AppData? {
        let panel = NSOpenPanel()
        panel.title = "从 JSON 备份恢复 Netlas"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? AppData.decode(from: data)
    }

    /// 列表导出为真正的 .xlsx（字节由 NodeListExport 组装），走系统保存面板。
    @MainActor
    static func exportNodeListXLSX(_ xlsx: Data) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出列表为 Excel"
        panel.nameFieldStringValue = "Netlas-列表-\(dateOnlyFormatter.string(from: Date())).xlsx"
        if let xlsxType = UTType(filenameExtension: "xlsx") {
            panel.allowedContentTypes = [xlsxType]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try xlsx.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    /// 导入案件台账：只接受 .xlsx，读取后交给导入预览 sheet。
    @MainActor
    static func pickExcelForImport() -> (url: URL, data: Data)? {
        let panel = NSOpenPanel()
        panel.title = "导入案件台账 (.xlsx)"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let xlsxType = UTType(filenameExtension: "xlsx") {
            panel.allowedContentTypes = [xlsxType]
        }
        guard panel.runModal() == .OK,
              let url = panel.url,
              let data = try? Data(contentsOf: url) else { return nil }
        return (url, data)
    }

    /// 导出 16 列案件台账（双工作表）。
    @MainActor
    static func exportCaseLedgerXLSX(_ xlsx: Data) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出案件台账 (.xlsx)"
        panel.nameFieldStringValue = "案件台账-\(dateOnlyFormatter.string(from: Date())).xlsx"
        if let xlsxType = UTType(filenameExtension: "xlsx") {
            panel.allowedContentTypes = [xlsxType]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try xlsx.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    @MainActor
    static func exportDeadlinesICS(nodes: [Node], projects: [Project]) -> URL? {
        let panel = NSSavePanel()
        panel.title = "导出重要期限到日历"
        panel.nameFieldStringValue = "Netlas-重要期限.ics"
        if let icsType = UTType(filenameExtension: "ics") {
            panel.allowedContentTypes = [icsType]
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let ics = generateICS(nodes: nodes, projects: projects)
        do {
            try ics.data(using: .utf8)?.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }

    // MARK: - Private

    private static func escape(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\r\n", with: "\\n")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}
