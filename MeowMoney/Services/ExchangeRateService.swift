import Foundation
import Observation

// MARK: - 錯誤

enum ExchangeRateError: Error, Equatable {
    /// 連不上、逾時、被中斷。
    case network
    /// 非 2xx 的 HTTP 狀態。
    case httpStatus(Int)
    /// 回應裡沒有可用的 TWD 匯率（缺幣別、缺 twd、非數字、<= 0）。
    case missingRate
    /// 不是預期的 JSON（含缺少或無法解析的資料日期）。
    case malformedResponse
}

// MARK: - API（純函式：組請求、解回應）

/// fawazahmed0/currency-api（CC0-1.0，無流量限制、無標示要求）。
/// 主站 jsDelivr CDN，備援 Cloudflare Pages；官方要求使用者自己做備援，主站失敗就換備援。
/// 回應：`{"date":"2026-12-17","krw":{"twd":0.024513448,...}}`，沒有錯誤欄位、沒有下次更新時間。
/// 請求不帶任何參數、識別碼、自訂 header、cookie，也不送使用者資料。
enum ExchangeRateAPI {
    /// 依序嘗試：[主站, 備援]。
    static func urls(for currency: Currency) -> [URL] {
        let code = currency.code.lowercased()
        return [
            "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/\(code).min.json",
            "https://latest.currency-api.pages.dev/v1/currencies/\(code).min.json",
        ].map { URL(string: $0)! }
    }

    /// 每個網址的逾時（秒）。規格 §3.x：8 秒視為失敗。主站＋備援都失敗最壞等 `worstCaseWait`。
    static let requestTimeout: TimeInterval = 8
    static func worstCaseWait(for currency: Currency) -> TimeInterval {
        requestTimeout * Double(urls(for: currency).count)
    }

    static func request(for url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.httpMethod = "GET"
        r.timeoutInterval = requestTimeout
        r.httpShouldHandleCookies = false
        return r
    }

    /// 解析回應。HTTP 狀態先於內容判斷。`asOf` 為回應的 `date`（UTC 當天 00:00）。
    static func decode(data: Data, response: URLResponse, currency: Currency, now: Date) throws -> ExchangeRate {
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ExchangeRateError.httpStatus(http.statusCode)
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let dateText = obj["date"] as? String,
              let asOf = utcDate(dateText) else {
            throw ExchangeRateError.malformedResponse
        }
        guard let table = obj[currency.code.lowercased()] as? [String: Any],
              let number = table[Currency.home.code.lowercased()] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw ExchangeRateError.missingRate
        }
        let d = number.doubleValue
        // Double 的 description 是最短可還原表示（0.024513448），轉 Decimal 不會帶出二進位尾巴。
        guard d.isFinite, d > 0, let rate = Decimal(string: "\(d)"), rate > 0 else {
            throw ExchangeRateError.missingRate
        }
        return ExchangeRate(currency: currency, twdPerUnit: rate, asOf: asOf, nextUpdateAt: nil)
    }

    static var utcCalendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    /// "yyyy-MM-dd" -> 該日 UTC 00:00；格式不符 nil。
    static func utcDate(_ text: String) -> Date? {
        let p = text.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3, p[0].count == 4, p[1].count == 2, p[2].count == 2,
              let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]) else { return nil }
        let cal = utcCalendar
        guard let date = cal.date(from: DateComponents(year: y, month: m, day: d)),
              cal.dateComponents([.year, .month, .day], from: date) == DateComponents(year: y, month: m, day: d)
        else { return nil }
        return date
    }
}

// MARK: - 網路層（可注入）

protocol RateDataLoader: Sendable {
    func load(_ request: URLRequest) async throws -> (Data, URLResponse)
}

/// 正式用：ephemeral session，不存 cookie、不留 URL 快取。
struct URLSessionRateLoader: RateDataLoader {
    private let session: URLSession

    init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = ExchangeRateAPI.requestTimeout
        config.timeoutIntervalForResource = ExchangeRateAPI.requestTimeout   // 整個請求（含重導）也不超過 8 秒
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }
}

// MARK: - 快取＋抓取

/// 匯率的快取與更新。`@Observable`，畫面讀 `availability(for:)`／`isLoading`／`lastError` 即可。
///
/// 更新節奏（來源資料每天更新一次、沒有下次更新時間、沒有流量限制）：
/// - 沒快取：立刻抓。
/// - 快取的資料日期（UTC）已是今天：整天不再抓。
/// - 資料日期落後：距上次成功抓取滿 1 小時才再試（來源可能還沒發佈今天的資料）。
/// - 一次更新＝先試主站、失敗再試備援；兩個都失敗才算失敗，沿用舊快取，15 分鐘內不自動重試。
/// - `retry()`（使用者按重試）略過失敗冷卻與日期判斷，但距上次成功抓取要滿 5 分鐘。
@MainActor
@Observable
final class ExchangeRateStore {
    enum Availability: Equatable {
        /// 資料新鮮。
        case fresh(ExchangeRate)
        /// 有資料但落後 ≥ 3 天（`ExchangeRate.staleThresholdDays`）或上次更新失敗，畫面應標示「匯率為 <asOf> 的資料」。
        case stale(ExchangeRate)
        /// 沒快取、也抓不到。畫面顯示「暫時無法使用／重試」，不提供內建匯率。
        case unavailable
    }

    struct Cached: Codable {
        var rate: ExchangeRate
        var fetchedAt: Date
    }

    static let minRefetchInterval: TimeInterval = 3600
    static let minManualInterval: TimeInterval = 5 * 60
    static let failureBackoff: TimeInterval = 15 * 60

    static func cacheKey(for currency: Currency) -> String { "MeowMoney.exchangeRate.cache.\(currency.code)" }

    private(set) var isLoading = false
    /// 最近一次更新失敗的原因；成功後清掉。
    private(set) var lastError: ExchangeRateError?
    private var cache: [Currency: Cached] = [:]
    private var nextAttemptAllowedAt: Date = .distantPast

    @ObservationIgnored private let loader: RateDataLoader
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date

    init(loader: RateDataLoader = URLSessionRateLoader(),
         defaults: UserDefaults = .standard,
         now: @escaping () -> Date = { Date() }) {
        self.loader = loader
        self.defaults = defaults
        self.now = now
        for c in Currency.foreign {
            if let data = defaults.data(forKey: Self.cacheKey(for: c)),
               let cached = try? JSONDecoder().decode(Cached.self, from: data),
               cached.rate.currency == c {
                cache[c] = cached
            }
        }
    }

    // MARK: 讀取

    func rate(for currency: Currency) -> ExchangeRate? { cache[currency]?.rate }

    /// 目前可用的所有外幣匯率，直接餵給 `CurrencyAmountInput(rates:)`。
    var availableRates: [Currency: ExchangeRate] {
        cache.mapValues { $0.rate }
    }

    func availability(for currency: Currency) -> Availability {
        guard let c = cache[currency] else { return .unavailable }
        return (lastError != nil || c.rate.isStale(now: now())) ? .stale(c.rate) : .fresh(c.rate)
    }

    // MARK: 更新

    /// 該更新才更新（開 app／開記帳面板時呼叫都安全，不會連打）。
    func refreshIfNeeded() async {
        for c in Currency.foreign { await fetch(c, manual: false) }
    }

    /// 使用者按「重試」。
    func retry() async {
        for c in Currency.foreign { await fetch(c, manual: true) }
    }

    // MARK: 內部

    /// 資料日期落後幾天（走 `ExchangeRate.daysBehind`，UTC 基準）；沒有資料日期視為很舊。
    private func daysBehind(_ c: Cached) -> Int {
        c.rate.daysBehind(now: now()) ?? Int.max
    }

    private func shouldFetch(_ currency: Currency, manual: Bool) -> Bool {
        let t = now()
        if !manual && t < nextAttemptAllowedAt { return false }
        guard let c = cache[currency] else { return true }
        if manual { return t >= c.fetchedAt.addingTimeInterval(Self.minManualInterval) }
        if daysBehind(c) == 0 { return false }
        return t >= c.fetchedAt.addingTimeInterval(Self.minRefetchInterval)
    }

    private func fetch(_ currency: Currency, manual: Bool) async {
        guard !isLoading, shouldFetch(currency, manual: manual) else { return }
        isLoading = true
        defer { isLoading = false }
        let t = now()
        var failure: ExchangeRateError = .network
        for url in ExchangeRateAPI.urls(for: currency) {
            do {
                let (data, response) = try await loader.load(ExchangeRateAPI.request(for: url))
                let rate = try ExchangeRateAPI.decode(data: data, response: response, currency: currency, now: t)
                let cached = Cached(rate: rate, fetchedAt: t)
                cache[currency] = cached
                if let encoded = try? JSONEncoder().encode(cached) {
                    defaults.set(encoded, forKey: Self.cacheKey(for: currency))
                }
                lastError = nil
                nextAttemptAllowedAt = .distantPast
                return
            } catch {
                failure = (error as? ExchangeRateError) ?? .network
            }
        }
        lastError = failure
        nextAttemptAllowedAt = t.addingTimeInterval(Self.failureBackoff)
    }
}

// MARK: - DEBUG 驗收用：用啟動參數重現「無匯率／離線／過舊」

#if DEBUG
/// 只存在於 DEBUG build。啟動參數 `-MMRateDebug <none|offlineCached|stale>`：
/// - `none`：沒有快取、兩個來源都抓不到 -> 無匯率（重試也失敗）
/// - `offlineCached`：有昨天的快取、抓取失敗 -> 離線沿用舊資料
/// - `stale`：快取資料日期是 4 天前、抓取失敗 -> 匯率過舊
/// 使用獨立的 UserDefaults suite（每次啟動先清空），不碰真實快取；網路層一律失敗，不連網。
enum ExchangeRateDebug {
    enum Mode: String {
        case noRate = "none"
        case offlineCached, stale
    }

    static let argumentName = "-MMRateDebug"
    static let suiteName = "MeowMoney.rateDebug"

    /// 解析啟動參數；沒有、值不認得都回 nil（走正常路徑）。
    static func mode(from arguments: [String]) -> Mode? {
        guard let i = arguments.firstIndex(of: argumentName), i + 1 < arguments.count else { return nil }
        return Mode(rawValue: arguments[i + 1])
    }

    struct AlwaysFailLoader: RateDataLoader {
        func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
            throw URLError(.notConnectedToInternet)
        }
    }

    @MainActor
    static func makeStore(mode: Mode, now: Date = Date()) -> ExchangeRateStore {
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let daysAgo: Int? = {
            switch mode {
            case .noRate: return nil
            case .offlineCached: return 1
            case .stale: return 4
            }
        }()
        if let daysAgo {
            let cal = ExchangeRateAPI.utcCalendar
            let asOf = cal.date(byAdding: .day, value: -daysAgo, to: cal.startOfDay(for: now))!
            let cached = ExchangeRateStore.Cached(
                rate: ExchangeRate(currency: .krw, twdPerUnit: Decimal(string: "0.024513448")!,
                                   asOf: asOf, nextUpdateAt: nil),
                fetchedAt: now.addingTimeInterval(-2 * 3600))   // 已超過 1 小時，啟動時會嘗試抓取並失敗
            defaults.set(try? JSONEncoder().encode(cached), forKey: ExchangeRateStore.cacheKey(for: .krw))
        }
        return ExchangeRateStore(loader: AlwaysFailLoader(), defaults: defaults, now: { Date() })
    }
}
#endif
