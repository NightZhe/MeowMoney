import XCTest
@testable import MeowMoney

final class ExchangeRateParsingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_000_000)

    private func response(_ status: Int) -> URLResponse {
        HTTPURLResponse(url: ExchangeRateAPI.urls(for: .krw)[0], statusCode: status,
                        httpVersion: nil, headerFields: nil)!
    }

    private func decode(_ json: String, status: Int = 200) throws -> ExchangeRate {
        try ExchangeRateAPI.decode(data: Data(json.utf8), response: response(status), currency: .krw, now: now)
    }

    private let okJSON = #"{"date":"2026-12-17","krw":{"twd":0.024513448,"usd":0.000678,"jpy":0.1}}"#

    func testSuccessKeepsFullPrecision() throws {
        let r = try decode(okJSON)
        XCTAssertEqual(r.currency, .krw)
        XCTAssertEqual(r.twdPerUnit, Decimal(string: "0.024513448")!)   // 九位小數不可失真
        XCTAssertNil(r.nextUpdateAt)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(cal.dateComponents([.year, .month, .day, .hour], from: r.asOf!),
                       DateComponents(year: 2026, month: 12, day: 17, hour: 0))
    }

    func testMissingCurrencyObject() {
        XCTAssertThrowsError(try decode(#"{"date":"2026-12-17","usd":{"twd":30}}"#)) {
            XCTAssertEqual($0 as? ExchangeRateError, .missingRate)
        }
    }

    func testMissingTWD() {
        XCTAssertThrowsError(try decode(#"{"date":"2026-12-17","krw":{"usd":0.1}}"#)) {
            XCTAssertEqual($0 as? ExchangeRateError, .missingRate)
        }
    }

    func testNonPositiveOrWrongTypeRate() {
        for bad in ["0", "-0.5", "\"abc\"", "null", "true"] {
            let json = #"{"date":"2026-12-17","krw":{"twd":\#(bad)}}"#
            XCTAssertThrowsError(try decode(json), bad) {
                XCTAssertEqual($0 as? ExchangeRateError, .missingRate, bad)
            }
        }
    }

    func testMissingOrBadDate() {
        for json in [#"{"krw":{"twd":0.0245}}"#, #"{"date":"yesterday","krw":{"twd":0.0245}}"#] {
            XCTAssertThrowsError(try decode(json)) {
                XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
            }
        }
    }

    func testBrokenJSON() {
        for bad in ["not json {", "[1,2,3]", ""] {
            XCTAssertThrowsError(try decode(bad), bad) {
                XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
            }
        }
    }

    func testNon200() {
        for status in [404, 429, 500] {
            XCTAssertThrowsError(try decode(okJSON, status: status)) {
                XCTAssertEqual($0 as? ExchangeRateError, .httpStatus(status))
            }
        }
    }

    // MARK: - 請求不帶任何使用者資料

    func testTwoSourcesPrimaryThenFallback() {
        let urls = ExchangeRateAPI.urls(for: .krw).map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://cdn.jsdelivr.net/npm/@fawazahmed0/currency-api@latest/v1/currencies/krw.min.json",
            "https://latest.currency-api.pages.dev/v1/currencies/krw.min.json",
        ])
    }

    func testWorstCaseWaitIsBounded() {
        XCTAssertEqual(ExchangeRateAPI.requestTimeout, 8)
        XCTAssertEqual(ExchangeRateAPI.worstCaseWait(for: .krw), 16)
    }

    func testRequestsArePlainGET() {
        for url in ExchangeRateAPI.urls(for: .krw) {
            let req = ExchangeRateAPI.request(for: url)
            XCTAssertNil(URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(req.httpMethod, "GET")
            XCTAssertNil(req.httpBody)
            XCTAssertTrue((req.allHTTPHeaderFields ?? [:]).isEmpty)
            XCTAssertEqual(req.timeoutInterval, 8)
            XCTAssertFalse(req.httpShouldHandleCookies)
        }
    }

    // MARK: - ExchangeRate Codable 不失真

    func testExchangeRateCodableRoundTripKeepsDecimalExact() throws {
        let r = ExchangeRate(currency: .krw, twdPerUnit: Decimal(string: "0.024432")!,
                             asOf: now, nextUpdateAt: now.addingTimeInterval(86_400))
        let data = try JSONEncoder().encode(r)
        let back = try JSONDecoder().decode(ExchangeRate.self, from: data)
        XCTAssertEqual(back, r)
        XCTAssertEqual(back.twdPerUnit, Decimal(string: "0.024432")!)
    }
}
