import Foundation

/// 「有新版本」提示的判斷邏輯。
///
/// iOS 不允許 App 自己下載新程式碼來更新（App Store 審核準則 2.5.2），能做的是：
/// 打開 App 時問 App Store 目前上架的版號，比自己新就提示使用者去 App Store 更新。
/// 只送出 App 自己的 ID 給 Apple 的公開查詢 API，不帶任何使用者資料。
enum AppUpdateChecker {
    static let appStoreID = "6801542476"
    static let lookupURL = URL(string: "https://itunes.apple.com/lookup?id=\(appStoreID)&country=tw")!
    /// 直接開 App Store 的 App 頁（那裡就有「更新」按鈕）。
    static let storeURL = URL(string: "itms-apps://apps.apple.com/app/id\(appStoreID)")!
    /// 同一個新版本，按「稍後」之後至少隔這麼久才再提示一次。
    static let snoozeInterval: TimeInterval = 24 * 60 * 60

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - 純函式（有測試）

    /// 逐段比數字：「2.0.1」比「2.0」新、「2.10」比「2.9」新。缺的段當 0。
    static func isVersion(_ candidate: String, newerThan current: String) -> Bool {
        let a = components(candidate), b = components(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0
            let y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private static func components(_ version: String) -> [Int] {
        version.trimmingCharacters(in: .whitespaces)
            .split(separator: ".")
            .map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    /// 解析 iTunes lookup API 的回應；查無資料或格式不對回 nil。
    static func parseLatestVersion(from data: Data) -> String? {
        struct Response: Decodable {
            struct Result: Decodable { let version: String }
            let results: [Result]
        }
        return (try? JSONDecoder().decode(Response.self, from: data))?.results.first?.version
    }

    /// 要不要跳提示：商店版比較新，而且這個版本沒在最近 `snoozeInterval` 內提示過。
    static func shouldPrompt(
        latest: String,
        current: String,
        lastPromptedVersion: String?,
        lastPromptedAt: Date?,
        now: Date
    ) -> Bool {
        guard isVersion(latest, newerThan: current) else { return false }
        guard lastPromptedVersion == latest, let lastPromptedAt else { return true }
        return now.timeIntervalSince(lastPromptedAt) >= snoozeInterval
    }

    // MARK: - 網路與記錄

    /// 失敗（離線、逾時、格式變了）一律安靜回 nil：這是加分功能，不該打擾記帳。
    static func fetchLatestVersion(session: URLSession = .shared) async -> String? {
        #if DEBUG
        // 模擬器測試用：啟動參數 `-MMDebugStoreVersion 9.9` 假裝商店上有 9.9。
        if let fake = UserDefaults.standard.string(forKey: "MMDebugStoreVersion") { return fake }
        #endif
        var request = URLRequest(url: lookupURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.httpMethod = "GET"
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else { return nil }
        return parseLatestVersion(from: data)
    }

    private static let promptedVersionKey = "updatePrompt.lastVersion"
    private static let promptedAtKey = "updatePrompt.lastDate"

    /// 查一次，需要提示就回傳商店版號；同時記下「已提示」，讓「稍後」一天內不再跳。
    static func versionToPrompt(defaults: UserDefaults = .standard, now: Date = Date()) async -> String? {
        guard let latest = await fetchLatestVersion() else { return nil }
        guard shouldPrompt(
            latest: latest,
            current: currentVersion,
            lastPromptedVersion: defaults.string(forKey: promptedVersionKey),
            lastPromptedAt: defaults.object(forKey: promptedAtKey) as? Date,
            now: now
        ) else { return nil }
        defaults.set(latest, forKey: promptedVersionKey)
        defaults.set(now, forKey: promptedAtKey)
        return latest
    }
}
