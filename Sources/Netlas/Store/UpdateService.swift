import AppKit
import CryptoKit
import Foundation

struct ReleaseInfo: Identifiable, Equatable {
    let version: String
    let notes: String
    let downloadURL: URL?
    let sha256: String?
    let releasePageURL: URL?

    var id: String { "\(version)-\(downloadURL?.absoluteString ?? releasePageURL?.absoluteString ?? "")" }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case upToDate(current: String)
    case available(ReleaseInfo)
    case downloading(progress: Double)
    case readyToInstall(stagedAppURL: URL, info: ReleaseInfo)
    case error(String)
}

enum UpdateError: LocalizedError {
    case invalidManifest
    case invalidURL
    case badHTTPStatus(Int)
    case checksumMismatch
    case noAppBundle
    case unzipFailed

    var errorDescription: String? {
        switch self {
        case .invalidManifest: return "更新源返回的 JSON 无法识别"
        case .invalidURL: return "更新源地址无效"
        case .badHTTPStatus(let code): return "更新源返回 HTTP \(code)"
        case .checksumMismatch: return "下载文件 SHA-256 校验失败"
        case .noAppBundle: return "压缩包中未找到 Netlas.app"
        case .unzipFailed: return "解压更新包失败"
        }
    }
}

enum AutoCheckInterval: Int, CaseIterable, Identifiable {
    case sixHours = 6
    case daily = 24
    case weekly = 168

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .sixHours: return "每 6 小时"
        case .daily: return "每天"
        case .weekly: return "每周"
        }
    }
}

@MainActor
final class UpdateService: ObservableObject {
    nonisolated static let githubOwner = "rheatin"
    nonisolated static let githubRepo = "Netlas"
    /// 走 GitHub Releases CDN 静态清单，不受 api.github.com 共享 IP 60次/小时限流影响，并自带 SHA-256 校验。
    nonisolated static let defaultFeedURL = "https://github.com/\(githubOwner)/\(githubRepo)/releases/latest/download/appcast.json"
    nonisolated static let releasesPageURL = URL(string: "https://github.com/\(githubOwner)/\(githubRepo)/releases")!

    private static let autoCheckKey = "netlas.autoCheckUpdates"
    private static let intervalHoursKey = "netlas.autoCheckIntervalHours"
    private static let lastCheckedKey = "netlas.lastUpdateCheckTimestamp"

    @Published var state: UpdateState = .idle
    @Published var autoCheckEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoCheckEnabled, forKey: Self.autoCheckKey)
            if autoCheckEnabled { startAutoCheckTimer() }
        }
    }
    @Published var autoCheckInterval: AutoCheckInterval {
        didSet {
            UserDefaults.standard.set(autoCheckInterval.rawValue, forKey: Self.intervalHoursKey)
        }
    }
    @Published private(set) var lastCheckedAt: Date?

    private var timerTask: Task<Void, Never>?

    init() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.autoCheckKey) == nil {
            self.autoCheckEnabled = true
        } else {
            self.autoCheckEnabled = defaults.bool(forKey: Self.autoCheckKey)
        }
        let storedHours = defaults.integer(forKey: Self.intervalHoursKey)
        self.autoCheckInterval = AutoCheckInterval(rawValue: storedHours) ?? .daily
        let ts = defaults.double(forKey: Self.lastCheckedKey)
        self.lastCheckedAt = ts > 0 ? Date(timeIntervalSince1970: ts) : nil
    }

    var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "0.6.0"
    }

    /// 升级后首次启动检测：返回新版本号（如 "0.6.0"）并更新已见版本；
    /// 全新安装或 `-useSeed` 测试启动返回 nil 且不污染 UserDefaults。
    func consumeUpgradedVersionIfNeeded() -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard !args.contains("-useSeed") else { return nil }
        let defaults = UserDefaults.standard
        let key = "netlas.lastSeenAppVersion"
        let current = currentVersion
        guard let lastSeen = defaults.string(forKey: key), !lastSeen.isEmpty else {
            defaults.set(current, forKey: key)
            return nil
        }
        if lastSeen != current, Self.isNewerVersion(current, than: lastSeen) {
            defaults.set(current, forKey: key)
            return current
        }
        if lastSeen != current {
            defaults.set(current, forKey: key)
        }
        return nil
    }

    // MARK: - Pure helpers (StoreCheck-testable)

    static func shouldRunScheduledCheck(
        enabled: Bool,
        intervalHours: Int,
        lastCheckedAt: Date?,
        now: Date
    ) -> Bool {
        guard enabled else { return false }
        guard let lastCheckedAt else { return true }
        let intervalSeconds = TimeInterval(max(1, intervalHours) * 3600)
        return now.timeIntervalSince(lastCheckedAt) >= intervalSeconds
    }

    static func isNewerVersion(_ remote: String, than current: String) -> Bool {
        let lhs = versionComponents(remote)
        let rhs = versionComponents(current)
        let count = max(lhs.count, rhs.count)
        for index in 0..<count {
            let l = index < lhs.count ? lhs[index] : 0
            let r = index < rhs.count ? rhs[index] : 0
            if l != r { return l > r }
        }
        return false
    }

    static func parseReleaseJSON(_ data: Data) throws -> ReleaseInfo {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dictionary = object as? [String: Any] else {
            throw UpdateError.invalidManifest
        }

        // GitHub Releases API shape
        if let tag = dictionary["tag_name"] as? String {
            let notes = (dictionary["body"] as? String) ?? ""
            let pageURL = (dictionary["html_url"] as? String).flatMap(URL.init(string:))
            var downloadURL: URL?
            if let assets = dictionary["assets"] as? [[String: Any]] {
                let urls = assets.compactMap { asset -> URL? in
                    guard let raw = asset["browser_download_url"] as? String else { return nil }
                    return URL(string: raw)
                }
                downloadURL = urls.first { ["zip", "dmg"].contains($0.pathExtension.lowercased()) }
            }
            return ReleaseInfo(
                version: tag,
                notes: notes,
                downloadURL: downloadURL,
                sha256: nil,
                releasePageURL: pageURL
            )
        }

        // Custom static manifest shape
        guard let version = dictionary["version"] as? String else {
            throw UpdateError.invalidManifest
        }
        let notes = (dictionary["notes"] as? String) ?? ""
        let downloadURL = (dictionary["downloadURL"] as? String).flatMap(URL.init(string:))
        let sha256 = dictionary["sha256"] as? String
        return ReleaseInfo(
            version: version,
            notes: notes,
            downloadURL: downloadURL,
            sha256: sha256,
            releasePageURL: downloadURL
        )
    }

    // MARK: - Scheduled Auto-Check Timer

    /// 启动后台定时检查任务（幂等：重复调用不会派生多条任务）。
    /// 在 `-useSeed` 截屏/测试模式下跳过联网检查。
    func startAutoCheckTimer() {
        guard timerTask == nil else { return }
        guard !ProcessInfo.processInfo.arguments.contains("-useSeed") else { return }
        timerTask = Task { @MainActor [weak self] in
            // 冷启动 10 秒后再静默检查，避免影响首帧启动速度
            try? await Task.sleep(for: .seconds(10))
            while !Task.isCancelled {
                guard let self else { return }
                if Self.shouldRunScheduledCheck(
                    enabled: self.autoCheckEnabled,
                    intervalHours: self.autoCheckInterval.rawValue,
                    lastCheckedAt: self.lastCheckedAt,
                    now: Date()
                ) {
                    self.checkForUpdates(silent: true)
                }
                // 每 30 分钟唤醒检查一次是否到达配置的检查周期
                try? await Task.sleep(for: .seconds(1800))
            }
        }
    }

    // MARK: - Network

    func checkForUpdates(feedURLString: String = UpdateService.defaultFeedURL, silent: Bool = false) {
        let trimmed = feedURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), url.scheme != nil else {
            if !silent { state = .error(UpdateError.invalidURL.localizedDescription) }
            return
        }
        if !silent { state = .checking }

        Task {
            do {
                var request = URLRequest(url: url)
                request.setValue("Netlas/\(currentVersion) (macOS)", forHTTPHeaderField: "User-Agent")
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.timeoutInterval = 20
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw UpdateError.badHTTPStatus(http.statusCode)
                }
                let info = try Self.parseReleaseJSON(data)
                let now = Date()
                self.lastCheckedAt = now
                UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastCheckedKey)

                if Self.isNewerVersion(info.version, than: currentVersion) {
                    state = .available(info)
                } else if !silent {
                    state = .upToDate(current: currentVersion)
                }
            } catch {
                if !silent {
                    state = .error(error.localizedDescription)
                }
            }
        }
    }

    func downloadAndStage(_ info: ReleaseInfo) {
        guard let downloadURL = info.downloadURL else {
            state = .error("该版本没有可下载的安装包")
            return
        }
        guard downloadURL.pathExtension.lowercased() == "zip" else {
            NSWorkspace.shared.open(downloadURL)
            state = .error("已打开下载页面，请在浏览器中完成安装")
            return
        }

        state = .downloading(progress: 0.05)
        Task {
            do {
                let (data, response) = try await URLSession.shared.data(from: downloadURL)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    throw UpdateError.badHTTPStatus(http.statusCode)
                }
                state = .downloading(progress: 0.55)

                if let expected = info.sha256?.lowercased(), !expected.isEmpty {
                    let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                    guard actual == expected else { throw UpdateError.checksumMismatch }
                }

                let staging = FileManager.default.temporaryDirectory
                    .appendingPathComponent("NetlasUpdate-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                let archiveURL = staging.appendingPathComponent("update.zip")
                try data.write(to: archiveURL)
                state = .downloading(progress: 0.75)

                let extracted = staging.appendingPathComponent("extracted", isDirectory: true)
                try FileManager.default.createDirectory(at: extracted, withIntermediateDirectories: true)
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
                process.arguments = ["-xk", archiveURL.path, extracted.path]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw UpdateError.unzipFailed }

                guard let appURL = Self.findAppBundle(in: extracted) else {
                    throw UpdateError.noAppBundle
                }
                state = .downloading(progress: 1.0)
                state = .readyToInstall(stagedAppURL: appURL, info: info)
            } catch {
                state = .error(error.localizedDescription)
            }
        }
    }

    func installAndRelaunch(stagedAppURL: URL) {
        guard stagedAppURL.pathExtension.lowercased() == "app" else {
            NSWorkspace.shared.open(stagedAppURL)
            return
        }

        let currentAppURL = Bundle.main.bundleURL
        guard currentAppURL.pathExtension.lowercased() == "app",
              FileManager.default.isWritableFile(atPath: currentAppURL.deletingLastPathComponent().path) else {
            NSWorkspace.shared.open(stagedAppURL)
            return
        }

        let pid = ProcessInfo.processInfo.processIdentifier
        let script = """
        PID="$1"
        CURRENT_APP="$2"
        STAGED_APP="$3"
        BACKUP_APP="${CURRENT_APP}.old"

        for _ in $(seq 1 100); do
          if ! kill -0 "$PID" 2>/dev/null; then break; fi
          sleep 0.1
        done

        rm -rf "$BACKUP_APP"
        if mv "$CURRENT_APP" "$BACKUP_APP"; then
          if /usr/bin/ditto "$STAGED_APP" "$CURRENT_APP"; then
            rm -rf "$BACKUP_APP"
          else
            mv "$BACKUP_APP" "$CURRENT_APP"
          fi
        fi
        /usr/bin/open -n "$CURRENT_APP"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "netlas-updater", "\(pid)", currentAppURL.path, stagedAppURL.path]
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        do {
            try helper.run()
            UserDefaults.standard.synchronize()
            // 关键：当设置弹窗（modal sheet）处于打开态时，macOS 的 NSApp.terminate(nil) 会被弹窗拦截；
            // 先关闭所有附着 sheet 再退出，并在 0.35s 兜底直接 exit(0)，确保更新助手立刻替换并重启新版。
            for window in NSApp.windows {
                if let sheet = window.attachedSheet {
                    window.endSheet(sheet)
                }
            }
            NSApp.terminate(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                exit(0)
            }
        } catch {
            state = .error("无法启动更新助手：\(error.localizedDescription)")
        }
    }

    // MARK: - Private

    private static func versionComponents(_ raw: String) -> [Int] {
        let stripped = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "v"))
        return stripped.split(separator: ".").map { component in
            let digits = component.prefix { $0.isNumber }
            return Int(digits) ?? 0
        }
    }

    private static func findAppBundle(in root: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }
        var fallback: URL?
        for case let url as URL in enumerator where url.pathExtension.lowercased() == "app" {
            if url.lastPathComponent == "Netlas.app" { return url }
            if fallback == nil { fallback = url }
        }
        return fallback
    }
}
