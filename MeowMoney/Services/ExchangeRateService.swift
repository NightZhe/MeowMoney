import Foundation
import Observation

// MARK: - 錯誤

enum ExchangeRateError: Error, Equatable {
    /// 連不上、逾時、被中斷。
    case network
    /// HTTP 429：來源會鎖 20 分鐘。
    case rateLimited
    case httpStatus(Int)
    /// 來源回 `result: "error"`，附 `error-type`。
    case apiError(String)
    /// 回應裡沒有可用的 TWD 匯率（缺、非數字、<= 0）。
    case missingRate
    /// 不是預期的 JSON。
    case malformedResponse
}

// MARK: - API（純函式：組請求、解回應）

/// ExchangeRate-API open endpoint（免金鑰）：`GET https://open.er-api.com/v6/latest/<外幣>`。
/// 請求不帶任何參數、識別碼、自訂 header、cookie，也不送使用者資料。
enum ExchangeRateAPI {
    static func url(for currency: Currency) -> URL {
        URL(string: "https://open.er-api.com/v6/latest/\(currency.code)")!
    }

    static func request(for currency: Currency) -> URLRequest {
        var r = URLRequest(url: url(for: currency))
        r.httpMethod = "GET"
        r.timeoutInterval = 10
        r.httpShouldHandleCookies = false
        return r
    }

    /// 解析回應。HTTP 狀態先於內容判斷（429 的 body 不重要）。
    static func decode(data: Data, response: URLResponse, currency: Currency, now: Date) throws -> ExchangeRate {
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 { throw ExchangeRateError.rateLimited }
            guard (200..<300).contains(http.statusCode) else { throw ExchangeRateError.httpStatus(http.statusCode) }
        }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw ExchangeRateError.malformedResponse
        }
        guard let result = obj["result"] as? String else { throw ExchangeRateError.malformedResponse }
        guard result == "success" else {
            throw ExchangeRateError.apiError((obj["error-type"] as? String) ?? "unknown")
        }
        guard (obj["base_code"] as? String)?.uppercased() == currency.code else {
            throw ExchangeRateError.malformedResponse
        }
        guard let rates = obj["rates"] as? [String: Any],
              let number = rates[Currency.home.code] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw ExchangeRateError.missingRate
        }
        let d = number.doubleValue
        // Double 的 description 是最短可還原表示（0.024432），轉 Decimal 不會帶出二進位尾巴。
        guard d.isFinite, d > 0, let rate = Decimal(string: "\(d)"), rate > 0 else {
            throw ExchangeRateError.missingRate
        }
        func date(_ key: String) -> Date? {
            (obj[key] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
        }
        return ExchangeRate(currency: currency, twdPerUnit: rate,
                            asOf: date("time_last_update_unix"), nextUpdateAt: date("time_next_update_unix"))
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
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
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
/// 抓取節奏（來源每天更新一次，一小時內重抓會被計入限額，超限鎖 20 分鐘）：
/// - 沒快取：立刻抓。
/// - 有快取：距上次成功抓取滿 1 小時，且已過來源的 `nextUpdateAt`（沒有該值則滿 6 小時）才重抓。
/// - 失敗後 15 分鐘內不自動重抓；429 之後 25 分鐘內連手動重試都不送請求（鎖定時間會跨 app 重開）。
@MainActor
@Observable
final class ExchangeRateStore {
    enum Availability: Equatable {
        /// 資料新鮮。
        case fresh(ExchangeRate)
        /// 有資料但已過期或上次更新失敗，畫面應標示「匯率為 <asOf> 的資料」。
        case stale(ExchangeRate)
        /// 沒快取、也抓不到。畫面顯示「暫時無法使用／重試」，不提供內建匯率。
        case unavailable
    }

    private struct Cached: Codable {
        var rate: ExchangeRate
        var fetchedAt: Date
    }

    static let minRefetchInterval: TimeInterval = 3600
    static let fallbackLifetime: TimeInterval = 6 * 3600
    static let failureBackoff: TimeInterval = 15 * 60
    static let rateLimitLock: TimeInterval = 25 * 60
    static let blockedUntilKey = "MeowMoney.exchangeRate.blockedUntil"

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
        let expired = now() >= expiry(of: c)
        return (lastError != nil || expired) ? .stale(c.rate) : .fresh(c.rate)
    }

    // MARK: 更新

    /// 該更新才更新（開 app／開記帳面板時呼叫都安全，不會連打）。
    func refreshIfNeeded() async {
        for c in Currency.foreign { await fetch(c, manual: false) }
    }

    /// 使用者按「重試」。略過失敗冷卻，但仍遵守 429 鎖定與「距上次成功 1 小時」。
    func retry() async {
        for c in Currency.foreign { await fetch(c, manual: true) }
    }

    // MARK: 內部

    private func expiry(of c: Cached) -> Date {
        c.rate.nextUpdateAt ?? c.fetchedAt.addingTimeInterval(Self.fallbackLifetime)
    }

    private var blockedUntil: Date {
        Date(timeIntervalSince1970: defaults.double(forKey: Self.blockedUntilKey))
    }

    private func shouldFetch(_ currency: Currency, manual: Bool) -> Bool {
        let t = now()
        if t < blockedUntil { return false }
        if !manual && t < nextAttemptAllowedAt { return false }
        guard let c = cache[currency] else { return true }
        if t < c.fetchedAt.addingTimeInterval(Self.minRefetchInterval) { return false }
        if manual { return true }
        return t >= expiry(of: c)
    }

    private func fetch(_ currency: Currency, manual: Bool) async {
        guard !isLoading, shouldFetch(currency, manual: manual) else { return }
        isLoading = true
        defer { isLoading = false }
        let t = now()
        do {
            let (data, response) = try await loader.load(ExchangeRateAPI.request(for: currency))
            let rate = try ExchangeRateAPI.decode(data: data, response: response, currency: currency, now: t)
            let cached = Cached(rate: rate, fetchedAt: t)
            cache[currency] = cached
            if let encoded = try? JSONEncoder().encode(cached) {
                defaults.set(encoded, forKey: Self.cacheKey(for: currency))
            }
            lastError = nil
            nextAttemptAllowedAt = .distantPast
        } catch {
            let mapped = (error as? ExchangeRateError) ?? .network
            lastError = mapped
            if mapped == .rateLimited {
                let until = t.addingTimeInterval(Self.rateLimitLock)
                defaults.set(until.timeIntervalSince1970, forKey: Self.blockedUntilKey)
                nextAttemptAllowedAt = until
            } else {
                nextAttemptAllowedAt = t.addingTimeInterval(Self.failureBackoff)
            }
        }
    }
}
