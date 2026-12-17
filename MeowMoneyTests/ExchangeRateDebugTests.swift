import XCTest
@testable import MeowMoney

#if DEBUG
@MainActor
final class ExchangeRateDebugTests: XCTestCase {
    func testArgumentParsing() {
        XCTAssertEqual(ExchangeRateDebug.mode(from: ["app", "-MMRateDebug", "none"]), .noRate)
        XCTAssertEqual(ExchangeRateDebug.mode(from: ["-MMRateDebug", "offlineCached"]), .offlineCached)
        XCTAssertEqual(ExchangeRateDebug.mode(from: ["-MMRateDebug", "stale", "-x", "y"]), .stale)
        XCTAssertNil(ExchangeRateDebug.mode(from: []))
        XCTAssertNil(ExchangeRateDebug.mode(from: ["-MMRateDebug"]))
        XCTAssertNil(ExchangeRateDebug.mode(from: ["-MMRateDebug", "bogus"]))
    }

    func testNoneModeHasNoRateAndFetchFails() async {
        let store = ExchangeRateDebug.makeStore(mode: .noRate)
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
        await store.refreshIfNeeded()
        await store.retry()
        XCTAssertEqual(store.availability(for: .krw), .unavailable)
        XCTAssertEqual(store.lastError, .network)
    }

    func testOfflineCachedModeKeepsOldRateAndMarksStaleAfterFailure() async {
        let store = ExchangeRateDebug.makeStore(mode: .offlineCached)
        await store.refreshIfNeeded()
        guard case .stale(let r) = store.availability(for: .krw) else { return XCTFail("expected stale") }
        XCTAssertEqual(r.twdPerUnit, Decimal(string: "0.024513448")!)
        XCTAssertEqual(store.lastError, .network)
    }

    func testStaleModeIsFourDaysOld() async {
        let store = ExchangeRateDebug.makeStore(mode: .stale)
        guard case .stale(let r) = store.availability(for: .krw) else { return XCTFail("expected stale") }
        let days = ExchangeRateAPI.utcCalendar.dateComponents([.day], from: r.asOf!, to: Date()).day
        XCTAssertGreaterThanOrEqual(days ?? 0, 3)
        XCTAssertLessThanOrEqual(days ?? 99, 4)
    }

    func testDebugDoesNotTouchRealCache() {
        let real = UserDefaults.standard
        let before = real.data(forKey: ExchangeRateStore.cacheKey(for: .krw))
        _ = ExchangeRateDebug.makeStore(mode: .stale)
        XCTAssertEqual(real.data(forKey: ExchangeRateStore.cacheKey(for: .krw)), before)
    }
}
#endif
