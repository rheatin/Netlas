import Foundation

/// 详细加载结果：区分空文件、普通加载、旧版迁移与未来版本只读保护。
enum LoadOutcome {
    case empty
    case loaded(AppData)
    case migrated(AppData, fromVersion: Int, backupURL: URL?)
    case newerSchema(AppData, fileVersion: Int, backupURL: URL?)
}

/// JSON 文件实现：~/Library/Application Support/Netlas/data.json
/// 所有安全快照写入同级 `Backups/`，绝不静默覆盖用户唯一数据文件。
struct JSONFileStore {
    private final class DailyBackupCache: @unchecked Sendable {
        private let lock = NSLock()
        private var lastDailyBackupDay: String?

        func needsBackup(for day: String) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return lastDailyBackupDay != day
        }

        func markCompleted(for day: String) {
            lock.lock()
            defer { lock.unlock() }
            lastDailyBackupDay = day
        }
    }

    let fileURL: URL
    let backupsDirectoryURL: URL
    let isCustomLocation: Bool
    private let dailyBackupCache = DailyBackupCache()

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
            self.isCustomLocation = true
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.fileURL = base.appendingPathComponent("Netlas/data.json", conformingTo: .json)
            self.isCustomLocation = false
        }
        self.backupsDirectoryURL = self.fileURL
            .deletingLastPathComponent()
            .appendingPathComponent("Backups", isDirectory: true)
    }

    func load() throws -> AppData? {
        switch try loadDetailed() {
        case .empty:
            return nil
        case .loaded(let data):
            return data
        case .migrated(let data, _, _), .newerSchema(let data, _, _):
            return data
        }
    }

    func loadDetailed() throws -> LoadOutcome {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .empty }
        let rawBytes = try Data(contentsOf: fileURL)
        let decoded = try AppData.decodeWithMeta(from: rawBytes)

        if decoded.sourceVersion < AppData.currentSchemaVersion {
            let backupURL = createSnapshot(
                from: rawBytes,
                prefix: "data-pre-v\(AppData.currentSchemaVersion)"
            )
            return .migrated(decoded.data, fromVersion: decoded.sourceVersion, backupURL: backupURL)
        }

        if decoded.sourceVersion > AppData.currentSchemaVersion {
            let backupURL = createSnapshot(
                from: rawBytes,
                prefix: "data-newer-v\(decoded.sourceVersion)"
            )
            return .newerSchema(decoded.data, fileVersion: decoded.sourceVersion, backupURL: backupURL)
        }

        return .loaded(decoded.data)
    }

    func save(_ data: AppData) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let encoded = try encoder.encode(data)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try encoded.write(to: fileURL, options: [.atomic])
        writeDailyRollingBackupIfNeeded(encoded)
    }

    // MARK: - Safety snapshots

    func createSnapshot(from rawBytes: Data, prefix: String) -> URL? {
        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: backupsDirectoryURL, withIntermediateDirectories: true)
            let stamp = Self.timestampFormatter.string(from: Date())
            var candidate = backupsDirectoryURL.appendingPathComponent("\(prefix)-\(stamp).json")
            if fileManager.fileExists(atPath: candidate.path) {
                candidate = backupsDirectoryURL.appendingPathComponent(
                    "\(prefix)-\(stamp)-\(UUID().uuidString.prefix(8)).json"
                )
            }
            try rawBytes.write(to: candidate, options: [.atomic])
            return candidate
        } catch {
            return nil
        }
    }

    func quarantineCorruptFile() -> URL? {
        guard let rawBytes = try? Data(contentsOf: fileURL) else { return nil }
        return createSnapshot(from: rawBytes, prefix: "data-corrupt")
    }

    func writeDailyRollingBackupIfNeeded(_ encoded: Data, maxSnapshots: Int = 10) {
        let day = Self.currentDayStamp()
        guard dailyBackupCache.needsBackup(for: day) else { return }

        let fileManager = FileManager.default
        do {
            try fileManager.createDirectory(at: backupsDirectoryURL, withIntermediateDirectories: true)
            let dailyURL = backupsDirectoryURL.appendingPathComponent("data-daily-\(day).json")
            if !fileManager.fileExists(atPath: dailyURL.path) {
                try encoded.write(to: dailyURL, options: [.atomic])
            }

            let dailyFiles = (try? fileManager.contentsOfDirectory(
                at: backupsDirectoryURL,
                includingPropertiesForKeys: nil
            )) ?? []
            let snapshots = dailyFiles
                .filter { $0.lastPathComponent.hasPrefix("data-daily-") && $0.pathExtension == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            if snapshots.count > maxSnapshots {
                for oldURL in snapshots.prefix(snapshots.count - maxSnapshots) {
                    try? fileManager.removeItem(at: oldURL)
                }
            }
            dailyBackupCache.markCompleted(for: day)
        } catch {
            // 每日快照失败不应阻断主数据保存。
        }
    }

    func backupDirectoryURL() -> URL? {
        backupsDirectoryURL
    }

    // MARK: - Formatters

    private static let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        return formatter
    }()

    private static func currentDayStamp() -> String {
        let ordinal = CalendarDayIndex.dayOrdinal(for: Date())
        let c = CalendarDayIndex.civilDate(fromUnixDay: ordinal)
        let mm = c.month < 10 ? "0\(c.month)" : "\(c.month)"
        let dd = c.day < 10 ? "0\(c.day)" : "\(c.day)"
        return "\(c.year)\(mm)\(dd)"
    }
}
