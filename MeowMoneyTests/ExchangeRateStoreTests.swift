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

    private func json(rate: String = "0.024432", next: TimeInterval) -> Data {
        Data("""
        {"result":"success","time_last_update_unix":\(Int(t0.timeIntervalSince1970)),
         "time_next_update_unix":\(Int(next)),"base_code":"KRW","rates":{"TWD":\(rate)}}
        """.utf8)
    }

    private func makeStore(_ loader: FakeLoader, _ clock: Clock) -> ExchangeRateStore {
        ExchangeRateStore(loader: loader, defaults: defaults, now: { clock.t })
    }

    func testNoCacheAndFetchFailsMeansUnavailable() async {
        let loader = FakeLoader()   // 預設全部失敗
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
        XCTAssertEqual(store.lastError, .network)
        XCTAssertNil(store.rate(for: .krw))
    }

    func testSuccessfulFetchIsFreshAndPersisted() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        guard case .fresh(let r) = store.availability(for: .krw) else { return XCTFail("expected fresh") }
        XCTAssertEqual(r.twdPerUnit, Decimal(string: "0.024432")!)
        XCTAssertNil(store.lastError)

        // app 重開：新的 store 讀同一個 defaults，不連網就有匯率
        let loader2 = FakeLoader()
        let store2 = makeStore(loader2, clock)
        XCTAssertEqual(store2.rate(for: .krw)?.twdPerUnit, Decimal(string: "0.024432")!)
        await store2.refreshIfNeeded()
        XCTAssertEqual(loader2.callCount, 0, "快取未過期不重抓")
    }

    func testCacheHitDoesNotRefetch() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(3 * 3600)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1)
    }

    func testExpiredCacheRefetches() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [
            .success((json(next: t0.timeIntervalSince1970 + 86_400), 200)),
            .success((json(rate: "0.025", next: t0.timeIntervalSince1970 + 2 * 86_400), 200)),
        ]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(86_400 + 60)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 2)
        XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, Decimal(string: "0.025")!)
    }

    func testNeverRefetchWithinOneHourEvenIfNextUpdateAlreadyPassed() async {
        // 伺服器給的 next_update 已經過了（例如快取剛抓到就是舊資料），也要等滿一小時
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 - 10), 200))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(1800)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 1)
        clock.advance(1800 + 1)
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 2)
    }

    func testFetchFailureKeepsOldCacheAndMarksStale() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200)),
                          .failure(URLError(.timedOut))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(86_400 + 60)
        await store.refreshIfNeeded()
        guard case .stale(let r) = store.availability(for: .krw) else { return XCTFail("expected stale") }
        XCTAssertEqual(r.twdPerUnit, Decimal(string: "0.024432")!)
        XCTAssertEqual(r.asOf, Date(timeIntervalSince1970: t0.timeIntervalSince1970))
        XCTAssertEqual(store.lastError, .network)
    }

    func testFailureBackoffPreventsRetryStorm() async {
        let clock = Clock(t0)
        let loader = FakeLoader()      // 全部失敗
        let store = makeStore(loader, clock)
        for _ in 0..<5 { await store.refreshIfNeeded() }
        XCTAssertEqual(loader.callCount, 1, "失敗後冷卻期內不再打")
        clock.advance(16 * 60)
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.callCount, 2)
    }

    func testRetryBypassesFailureBackoffWhenNoCache() async {
        let loader = FakeLoader()
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        await store.retry()
        XCTAssertEqual(loader.callCount, 2)
        XCTAssertNotNil(store.rate(for: .krw))
    }

    func testRateLimit429BlocksEvenManualRetry() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((Data(#"{"result":"error"}"#.utf8), 429))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        XCTAssertEqual(store.lastError, .rateLimited)
        await store.retry()
        XCTAssertEqual(loader.callCount, 1, "429 鎖定期間手動重試也不送請求")
        clock.advance(26 * 60)
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400 * 2), 200))]
        await store.retry()
        XCTAssertEqual(loader.callCount, 2)
    }

    func testBadResponseDoesNotOverwriteGoodCache() async {
        let clock = Clock(t0)
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 3600), 200)),
                          .success((Data("garbage".utf8), 200))]
        let store = makeStore(loader, clock)
        await store.refreshIfNeeded()
        clock.advance(2 * 3600)
        await store.refreshIfNeeded()
        XCTAssertEqual(store.rate(for: .krw)?.twdPerUnit, Decimal(string: "0.024432")!)
        XCTAssertEqual(store.lastError, .malformedResponse)
    }

    func testCorruptedCacheIsIgnored() async {
        defaults.set(Data("junk".utf8), forKey: ExchangeRateStore.cacheKey(for: .krw))
        let loader = FakeLoader()
        let store = makeStore(loader, Clock(t0))
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
        _ = loader
    }

    func testRequestSentIsPlain() async {
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        let store = makeStore(loader, Clock(t0))
        await store.refreshIfNeeded()
        XCTAssertEqual(loader.requests.first?.url?.absoluteString, "https://open.er-api.com/v6/latest/KRW")
        XCTAssertTrue((loader.requests.first?.allHTTPHeaderFields ?? [:]).isEmpty)
    }

    func testAvailableRatesDictionary() async {
        let loader = FakeLoader()
        loader.results = [.success((json(next: t0.timeIntervalSince1970 + 86_400), 200))]
        let store = makeStore(loader, Clock(t0))
        XCTAssertTrue(store.availableRates.isEmpty)
        await store.refreshIfNeeded()
        XCTAssertEqual(store.availableRates[.krw]?.twdPerUnit, Decimal(string: "0.024432")!)
    }
}
