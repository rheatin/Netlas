import Foundation

/// 详细加载结果：区分空文件、普通加载、旧版迁移与未来版本只读保护。
enum LoadOutcome {
    case empty
    case loaded(AppData)
    case migrated(AppData, fromVersion: Int, backupURL: URL?)
    case newerSchema(AppData, fileVersion: Int, backupURL: URL?)
}

/// 持久化协议：视图层只依赖这个协议。
/// 将来换 SwiftData 或 iCloud 同步，只换实现，不动视图层。
protocol DataStore {
    /// 读数据；文件不存在返回 nil（由调用方载入种子数据）。
    func load() throws -> AppData?
    func save(_ data: AppData) throws
    /// 带版本/备份元数据的加载入口。
    func loadDetailed() throws -> LoadOutcome
    /// 将无法解码的原文件复制到备份目录（不删除原件）。
    func quarantineCorruptFile() -> URL?
    /// 安全备份目录；自定义内存 store 可为 nil。
    func backupDirectoryURL() -> URL?
}

extension DataStore {
    func loadDetailed() throws -> LoadOutcome {
        if let loaded = try load() {
            return .loaded(loaded)
        }
        return .empty
    }

    func quarantineCorruptFile() -> URL? { nil }
    func backupDirectoryURL() -> URL? { nil }
}
