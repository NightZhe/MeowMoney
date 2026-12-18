import XCTest
@testable import MeowMoney

/// 可注入的假網路層。
final class FakeLoader: RateDataLoader, @unchecked Sendable {
    var results: [Result<(Data, Int), Error>] = []
    private(set) var requests: [URLRequest] = []
    var callCount: Int { requests.count }

    func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let next = results.isEmpty ? .failure(URLError(.notConnectedToInternet)) : results.removeFirst()
        switch next {
        case .failure(let e): throw e
        case .success(let (data, status)):
            return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

final class Clock: @unchecked Sendable {
    var t: Date
    init(_ t: Date) { self.t = t }
    func advance(_ s: TimeInterval) { t = t.addingTimeInterval(s) }
}

@MainActor
final class ExchangeRateStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!
    private let t0 = Date(timeIntervalSince1970: 1_766_000_000)

    override func setUp() {
        super.setUp()
        suiteName = "test.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }
    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    /// 今天（測試時鐘）的 UTC 日期字串。
    private func day(_ offsetDays: Int, from base: Date? = nil) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let d = cal.date(byAdding: .day, value: offsetDays, to: base ?? t0)!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func json(rate: String = "0.024513448", date: String? = nil) -> Data {
        Data(#"{"date":"\#(date ?? day(0))","krw":{"twd":\#(rate),"usd":0.0007}}"#.utf8)
    }

    private func ok(rate: String = "0.024513448", date: String? = nil) -> Result<(Data, Int), Error> {
        .success((json(rate: rate, date: date), 200))
    }

    private func makeStore(_ loader: FakeLoader, _ clock: Clock) -> ExchangeRateStore {
        ExchangeRateStore(loader: loader, defaults: defaults, now: { clock.t })
    }

    private let precise = Decimal(string: "0.024513448")!

    func testNoCacheAndBothSourcesFailMeansUnavailable() async {
        let loader = FakeLoader()   // 預設全部失敗
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
        XCTAssertEqual(store.lastError, .network)
        XCTAssertNil(store.rate(for: .krw))
        XCTAssertEqual(loader.callCount, 2, "主站＋備援各試一次")
    }

    func testPrimarySuccessDoesNotTouchFallback() async {
        let loader = FakeLoader()
        loader.results = [ok()]
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1)
        XCTAssertTrue(loader.requests[0].url!.absoluteString.hasPrefix("https://cdn.jsdelivr.net/"))
        guard case .fresh(let r) = store.availability(for: .krw) else { return XCTFail("expected fresh") }
        XCTAssertEqual(r.twdPerUnit, precise)
        XCTAssertNil(store.lastError)
    }

    func testPrimaryFailsFallbackSucceeds() async {
        let failures: [Result<(Data, Int), Error>] = [
            .failure(URLError(.timedOut)),
            .success((json(), 503)),
            .success((Data("garbage".utf8), 200)),
            .success((Data(#"{"date":"2026-12-18","krw":{"usd":1}}"#.utf8), 200)),
            .success((Data(#"{"date":"2026-12-18","krw":{"twd":0}}"#.utf8), 200)),
        ]
        for primary in failures {
            defaults.removePersistentDomain(forName: suiteName)
            let loader = FakeLoader()
            loader.results = [primary, ok()]
            let store = makeStore(loader, Clock(t0))
            await store.refreshIfNeeded()
            XCTAssertEqual(loader.callCount, 2)
            XCTAssertTrue(loader.requests[1].url!.absoluteString.hasPrefix("https://latest.currency-api.pages.dev/"))
            XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, precise)
            XCTAssertNil(store.lastError, "備援成功不算失敗")
        }
    }

    func testPersistedAndRestoredWithoutRefetchWhenDataIsToday() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok()]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()

        let loader2 = FakeLoader()
        let store2 = makeStore(loader2, clock)
        XCTAssertEqual(store2.rate(for: .krw)?.twdPerUnit, precise, "重開 app 仍有匯率且不失真")
        await store2.refreshIfNeeded()
        XCTAssertEqual(loader2.callCount, 0, "快取資料日期已是今天（UTC）不重抓")
    }

    func testTodayDataNeverRefetchedAllDay() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok()]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(3600)   // 同一個 UTC 日內
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1)
    }

    func testOldDataRefetchesButNotWithinOneHour() async {
        // 資料日期落後（昨天），來源可能還沒更新：每小時最多試一次
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok(date: day(-1)), ok(date: day(-1)), ok(rate: "0.025", date: day(0))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1)
        clock.advance(1800)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1, "未滿一小時不重抓")
        clock.advance(1800 + 1)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 2)
        clock.advance(3601)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 3)
        XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, Decimal(string: "0.025")!)
    }

    func testBothFailKeepsOldCacheAndMarksStale() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok(date: day(-1))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(3601)
        await store.refreshIfNeeded()   // 兩站都失敗（預設）
        guard case .stale(let r) = store.availability(for: .krw) else { return XCTFail("expected stale") }
        XCTAssertEqual(r.twdPerUnit, precise)
        XCTAssertNotNil(r.asOf)
        XCTAssertEqual(store.lastError, .network)
    }

    func testFailureBackoffPreventsRetryStorm() async {
        let clock = Clock(t0)
        let loader = FakeLoader()      // 全部失敗
        let store = makeStore(loader, clock)
        for _ in 0..<5 { await store.refreshIfNeeded() }
        XCTAssertEqual(loader.callCount, 2, "一次更新＝主站＋備援；冷卻期內不再打")
        clock.advance(16 * 60)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 4)
    }

    func testRetryBypassesFailureBackoffWhenNoCache() async {
        let loader = FakeLoader()
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        loader.results = [ok()]
        await store.retry()
        XCTAssertEqual(loader.callCount, 3)
        XCTAssertNotNil(store.rate(for: .krw))
    }

    func testRetryWithCacheNeedsFiveMinutes() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok()]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        await store.retry()
        XCTAssertEqual(loader.callCount, 1)
        clock.advance(5 * 60 + 1)
        loader.results = [ok(rate: "0.026")]
        await store.retry()
        XCTAssertEqual(loader.callCount, 2)
        XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, Decimal(string: "0.026")!)
    }

    func testBadResponsesDoNotOverwriteGoodCache() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [ok(date: day(-1)),
                          .success((Data("garbage".utf8), 200)), .success((Data("garbage".utf8), 200))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(2 * 3600)
        await store.refreshIfNeeded()
        XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, precise)
        XCTAssertEqual(store.lastError, .malformedResponse)
    }

    func testCorruptedCacheIsIgnored() async {
        defaults.set(Data("junk".utf8), forKey: ExchangeRateStore.cacheKey(for: .krw))
        let store = makeStore(FakeLoader(), Clock(t0))
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
    }

    func testRequestsSentArePlain() async {
        let loader = FakeLoader()   // 兩站都失敗，檢查兩個請求
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.requests.count, 2)
        for r in loader.requests {
            XCTAssertTrue((r.allHTTPHeaderFields ?? [:]).isEmpty)
            XCTAssertNil(URLComponents(url: r.url!, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertNil(r.httpBody)
        }
    }

    func testAvailableRatesDictionary() async {
        let loader = FakeLoader()
        loader.results = [ok()]
        let store = makeStore(loader, Clock(t0))
        XCTAssertTrue(store.availableRates.isEmpty)
        await store.refreshIfNeeded()
        XCTAssertEqual(store.availableRates[.krw]?.twdPerUnit, precise)
    }
}
