import XCTest
@testable import MeowMoney

final class CurrencyDisplayFormatTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return c
    }

    private func date(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    // MARK: - 匯率顯示

    func testRateStringIsFixedFourDecimalsAndNotRoundedBackIntoStorage() {
        let rate = Decimal(string: "0.024432")!
        XCTAssertEqual(CurrencyDisplayFormat.rateString(rate), "0.0244")
        XCTAssertEqual(rate, Decimal(string: "0.024432")!)   // 顯示用的字串不影響原值
        XCTAssertEqual(CurrencyDisplayFormat.rateString(Decimal(string: "0.025")!), "0.0250")
    }

    // MARK: - 更新時間文案

    func testUpdatedTextHiddenWithinOneDayAndUsesCalendarDays() {
        let now = date(18, hour: 1)
        XCTAssertNil(CurrencyDisplayFormat.updatedText(asOf: date(18, hour: 0), now: now, calendar: calendar))
        // 只差 2 小時但跨日 → 昨天，仍不顯示
        XCTAssertNil(CurrencyDisplayFormat.updatedText(asOf: date(17, hour: 23), now: now, calendar: calendar))
        XCTAssertEqual(CurrencyDisplayFormat.updatedText(asOf: date(16, hour: 23), now: now, calendar: calendar), "2 天前更新")
        XCTAssertEqual(CurrencyDisplayFormat.updatedText(asOf: date(15), now: now, calendar: calendar), "3 天前更新")
    }

    func testFutureDateIsNotShown() {
        XCTAssertNil(CurrencyDisplayFormat.updatedText(asOf: date(20), now: date(18), calendar: calendar))
    }

    func testStaleThresholdIsThreeDays() {
        let now = date(18)
        XCTAssertFalse(CurrencyDisplayFormat.isStale(asOf: date(16), now: now, calendar: calendar))
        XCTAssertTrue(CurrencyDisplayFormat.isStale(asOf: date(15), now: now, calendar: calendar))
    }

    // MARK: - 輸入過濾

    func testKRWInputGroupsThousandsAndDropsDecimalPoint() {
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("8000", for: .krw), "8,000")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("8,0001", for: .krw), "80,001")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("8000.", for: .krw), "8,000")   // 「.」鍵無作用
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("1234567", for: .krw), "1,234,567")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("", for: .krw), "")
    }

    func testKRWInputCapsAtTenDigitsAndStripsLeadingZeros() {
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("12345678901", for: .krw), "1,234,567,890")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("05", for: .krw), "5")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("00", for: .krw), "0")
    }

    func testTWDInputRegroupsIntegerPartAndKeepsDecimals() {
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("1200.5", for: .twd), "1,200.5")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("8,0001", for: .twd), "80,001")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("12.", for: .twd), "12.")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized(".5", for: .twd), ".5")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("1.2.3", for: .twd), "1.23")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("100", for: .twd), "100")
    }

    func testTWDInputCapsTwelveCharactersExcludingCommas() {
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("1234567890123", for: .twd), "123,456,789,012")
    }

    /// 回歸：刪掉千分位數字的最後一位後，殘留的逗號要重排（327,430 → 刪一位 → 327,43 → 32,743）。
    func testDeletingADigitRegroupsThousandsForBothCurrencies() {
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("327,43", for: .krw), "32,743")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("327,43", for: .twd), "32,743")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized("1,00", for: .krw), "100")
        XCTAssertEqual(CurrencyDisplayFormat.sanitized(",", for: .krw), "")
    }

    func testKRWFormattedInputRoundTripsThroughAmountModel() {
        var input = CurrencyAmountInput(rates: [.krw: ExchangeRate(currency: .krw, twdPerUnit: Decimal(string: "0.0244")!, asOf: nil, nextUpdateAt: nil)])
        input.setDisplayCurrency(.krw)
        input.userEdited(CurrencyDisplayFormat.sanitized("8000", for: .krw))
        XCTAssertEqual(input.displayText, "8,000")
        XCTAssertEqual(input.savedAmount(), .success(SavedAmount(
            twdAmount: 195, originalAmount: 8000, originalCurrencyCode: "KRW", exchangeRate: Decimal(string: "0.0244")!)))
    }
}
