import XCTest
@testable import MeowMoney

final class ExchangeRateAgeTests: XCTestCase {
    private func utc(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        ExchangeRateAPI.utcCalendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }
    private func rate(asOf: Date?) -> ExchangeRate {
        ExchangeRate(currency: .krw, twdPerUnit: Decimal(string: "0.0245")!, asOf: asOf, nextUpdateAt: nil)
    }

    func testTaiwanMorningBoundary() {
        let r = rate(asOf: utc(2026, 12, 17))
        // 台灣 12/18 07:59 = UTC 12/17 23:59 -> 還是 0 天
        XCTAssertEqual(r.daysBehind(now: utc(2026, 12, 17, 23, 59)), 0)
        // 台灣 12/18 08:00 = UTC 12/18 00:00 -> 1 天
        XCTAssertEqual(r.daysBehind(now: utc(2026, 12, 18, 0, 0)), 1)
        // 台灣 12/19 07:59 -> 1 天；12/19 08:00 -> 2 天
        XCTAssertEqual(r.daysBehind(now: utc(2026, 12, 18, 23, 59)), 1)
        XCTAssertEqual(r.daysBehind(now: utc(2026, 12, 19, 0, 0)), 2)
    }

    func testThresholdsMatchSpec() {
        let r = rate(asOf: utc(2026, 12, 15))
        XCTAssertFalse(r.shouldShowAge(now: utc(2026, 12, 16, 12)))   // 1 天：不附
        XCTAssertTrue(r.shouldShowAge(now: utc(2026, 12, 17, 0)))     // 2 天：附 N 天前
        XCTAssertFalse(r.isStale(now: utc(2026, 12, 17, 12)))         // 2 天：不警示
        XCTAssertTrue(r.isStale(now: utc(2026, 12, 18, 0)))           // 3 天：警示
        XCTAssertEqual(ExchangeRate.ageDisplayThresholdDays, 2)
        XCTAssertEqual(ExchangeRate.staleThresholdDays, 3)
    }

    func testNoAsOfAndFutureAsOf() {
        XCTAssertNil(rate(asOf: nil).daysBehind(now: utc(2026, 12, 18)))
        XCTAssertFalse(rate(asOf: nil).isStale(now: utc(2026, 12, 18)))
        XCTAssertEqual(rate(asOf: utc(2026, 12, 20)).daysBehind(now: utc(2026, 12, 18)), 0)
    }

    @MainActor
    func testStoreAvailabilityUsesSameThreshold() {
        let suite = "test.age.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        defer { d.removePersistentDomain(forName: suite) }
        let now = utc(2026, 12, 18, 6)
        func availability(daysOld: Int) -> ExchangeRateStore.Availability {
            let cached = ExchangeRateStore.Cached(
                rate: rate(asOf: utc(2026, 12, 18 - daysOld)), fetchedAt: now)
            d.set(try? JSONEncoder().encode(cached), forKey: ExchangeRateStore.cacheKey(for: .krw))
            return ExchangeRateStore(loader: FakeLoader(), defaults: d, now: { now }).availability(for: .krw)
        }
        if case .fresh = availability(daysOld: 2) {} else { XCTFail("2 天仍是 fresh") }
        if case .stale = availability(daysOld: 3) {} else { XCTFail("3 天是 stale") }
    }
}
