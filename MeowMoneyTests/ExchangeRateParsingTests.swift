import XCTest
@testable import MeowMoney

final class ExchangeRateParsingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_766_000_000)

    private func response(_ status: Int) -> URLResponse {
        HTTPURLResponse(url: ExchangeRateAPI.url(for: .krw), statusCode: status,
                        httpVersion: nil, headerFields: nil)!
    }

    private func decode(_ json: String, status: Int = 200) throws -> ExchangeRate {
        try ExchangeRateAPI.decode(data: Data(json.utf8), response: response(status), currency: .krw, now: now)
    }

    private let okJSON = """
    {"result":"success","provider":"https://www.exchangerate-api.com","time_last_update_unix":1765929752,
     "time_next_update_unix":1766017002,"time_eol_unix":0,"base_code":"KRW",
     "rates":{"KRW":1,"TWD":0.024432,"USD":0.000678}}
    """

    func testSuccess() throws {
        let r = try decode(okJSON)
        XCTAssertEqual(r.currency, .krw)
        XCTAssertEqual(r.twdPerUnit, Decimal(string: "0.024432")!)   // 不可有 Double 尾巴
        XCTAssertEqual(r.asOf, Date(timeIntervalSince1970: 1_765_929_752))
        XCTAssertEqual(r.nextUpdateAt, Date(timeIntervalSince1970: 1_766_017_002))
    }

    func testApiErrorResult() {
        XCTAssertThrowsError(try decode(#"{"result":"error","error-type":"unsupported-code"}"#)) {
            XCTAssertEqual($0 as? ExchangeRateError, .apiError("unsupported-code"))
        }
    }

    func testMissingTWD() {
        XCTAssertThrowsError(try decode(#"{"result":"success","base_code":"KRW","rates":{"USD":0.1}}"#)) {
            XCTAssertEqual($0 as? ExchangeRateError, .missingRate)
        }
    }

    func testNonPositiveOrWrongTypeRate() {
        for bad in ["0", "-0.5", "\"abc\"", "null"] {
            let json = #"{"result":"success","base_code":"KRW","rates":{"TWD":\#(bad)}}"#
            XCTAssertThrowsError(try decode(json), bad) {
                XCTAssertEqual($0 as? ExchangeRateError, .missingRate, bad)
            }
        }
    }

    func testWrongBaseCode() {
        XCTAssertThrowsError(try decode(#"{"result":"success","base_code":"USD","rates":{"TWD":30}}"#)) {
            XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
        }
    }

    func testBrokenJSON() {
        XCTAssertThrowsError(try decode("not json {")) {
            XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
        }
        XCTAssertThrowsError(try decode("[1,2,3]")) {
            XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
        }
        XCTAssertThrowsError(try decode("")) {
            XCTAssertEqual($0 as? ExchangeRateError, .malformedResponse)
        }
    }

    func testHTTP429() {
        XCTAssertThrowsError(try decode(#"{"result":"error","error-type":"quota-reached"}"#, status: 429)) {
            XCTAssertEqual($0 as? ExchangeRateError, .rateLimited)
        }
    }

    func testHTTP500() {
        XCTAssertThrowsError(try decode(okJSON, status: 500)) {
            XCTAssertEqual($0 as? ExchangeRateError, .httpStatus(500))
        }
    }

    func testMissingTimestampsAreTolerated() throws {
        let r = try decode(#"{"result":"success","base_code":"KRW","rates":{"TWD":0.0244}}"#)
        XCTAssertNil(r.asOf)
        XCTAssertNil(r.nextUpdateAt)
    }

    // MARK: - 請求不帶任何使用者資料

    func testRequestIsPlainGET() {
        let req = ExchangeRateAPI.request(for: .krw)
        XCTAssertEqual(req.url?.absoluteString, "https://open.er-api.com/v6/latest/KRW")
        XCTAssertNil(URLComponents(url: req.url!, resolvingAgainstBaseURL: false)?.queryItems)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertNil(req.httpBody)
        XCTAssertTrue((req.allHTTPHeaderFields ?? [:]).isEmpty)
        XCTAssertEqual(req.timeoutInterval, 10)
        XCTAssertFalse(req.httpShouldHandleCookies)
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
