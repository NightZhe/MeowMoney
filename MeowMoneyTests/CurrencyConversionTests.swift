import XCTest
@testable import MeowMoney

final class CurrencyConversionTests: XCTestCase {
    private let rate = Decimal(string: "0.024432")!   // 1 KRW = 0.024432 TWD

    // MARK: - Currency

    func testCurrencyBasics() {
        XCTAssertEqual(Currency.twd.code, "TWD")
        XCTAssertEqual(Currency.krw.code, "KRW")
        XCTAssertEqual(Currency.krw.symbol, "₩")
        XCTAssertEqual(Currency.twd.symbol, "NT$")
        XCTAssertEqual(Currency.krw.chineseName, "韓元")
        XCTAssertEqual(Currency.twd.chineseName, "新台幣")
        XCTAssertEqual(Currency(code: "KRW"), .krw)
        XCTAssertNil(Currency(code: "JPY"))
        XCTAssertEqual(Currency.foreign, [.krw])
    }

    // MARK: - 四捨五入（half-up）

    func testRoundHalfUpBoundaries() {
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "0.5")!), 1)
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "0.4999999")!), 0)
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "1.5")!), 2)
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "2.5")!), 3)   // 不是銀行家捨入
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "194.5")!), 195)
        XCTAssertEqual(CurrencyConverter.round(Decimal(string: "195.456")!), 195)
    }

    func testKRWToTWDRounds() {
        // 8000 * 0.024432 = 195.456
        XCTAssertEqual(CurrencyConverter.twdAmount(fromForeign: 8000, rate: rate), 195)
        // 剛好 .5：1000 * 0.0245 = 24.5 -> 25
        XCTAssertEqual(CurrencyConverter.twdAmount(fromForeign: 1000, rate: Decimal(string: "0.0245")!), 25)
        // 10 韓元 ≈ 0.24 -> 0
        XCTAssertEqual(CurrencyConverter.twdAmount(fromForeign: 10, rate: rate), 0)
    }

    func testTWDToKRWRounds() {
        // 195 / 0.024432 = 7981.3...
        XCTAssertEqual(CurrencyConverter.foreignAmount(fromTWD: 195, rate: rate), 7981)
        XCTAssertEqual(CurrencyConverter.foreignAmount(fromTWD: 1, rate: rate), 41)
    }

    func testConvertThroughRatesDictionary() {
        let r = ExchangeRate(currency: .krw, twdPerUnit: rate, asOf: nil, nextUpdateAt: nil)
        XCTAssertEqual(CurrencyConverter.convert(8000, from: .krw, to: .twd, rates: [.krw: r]), 195)
        XCTAssertEqual(CurrencyConverter.convert(195, from: .twd, to: .krw, rates: [.krw: r]), 7981)
        XCTAssertEqual(CurrencyConverter.convert(195, from: .twd, to: .twd, rates: [:]), 195)
        XCTAssertNil(CurrencyConverter.convert(8000, from: .krw, to: .twd, rates: [:]))
    }

    func testDecimalPrecisionNoBinaryFloatDrift() {
        // 用 Double 算 0.1+0.2 會漂；Decimal 不會。1000 * 0.0245 要精準等於 24.5
        let exact = Decimal(1000) * Decimal(string: "0.0245")!
        XCTAssertEqual(exact, Decimal(string: "24.5")!)
    }

    // MARK: - Money 格式

    func testMoneyKRWFormatting() {
        XCTAssertEqual(Money.string(8000, in: .krw), "8,000")
        XCTAssertEqual(Money.symbolString(8000, in: .krw), "₩8,000")
        XCTAssertEqual(Money.symbolString(195, in: .twd), "NT$195")
    }
}
