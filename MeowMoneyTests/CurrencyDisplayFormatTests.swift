import XCTest
@testable import MeowMoney

final class CurrencyDisplayFormatTests: XCTestCase {
    // MARK: - 匯率顯示

    func testRateStringIsFixedFourDecimalsAndNotRoundedBackIntoStorage() {
        let rate = Decimal(string: "0.024432")!
        XCTAssertEqual(CurrencyDisplayFormat.rateString(rate), "0.0244")
        XCTAssertEqual(rate, Decimal(string: "0.024432")!)   // 顯示用的字串不影響原值
        XCTAssertEqual(CurrencyDisplayFormat.rateString(Decimal(string: "0.025")!), "0.0250")
    }

    func testAgeText() {
        XCTAssertEqual(CurrencyDisplayFormat.ageText(days: 2), "2 天前更新")
        XCTAssertEqual(CurrencyDisplayFormat.ageText(days: 5), "5 天前更新")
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
        XCTAssertEqual(CurrencyDisplayFormat.sanitized(".5", for: .twd), "0.5")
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

    // MARK: - 編輯與游標（applyEdit）

    private func edit(_ old: String, at location: Int, length: Int = 0, with replacement: String,
                      _ currency: Currency = .krw) -> CurrencyDisplayFormat.Edit? {
        CurrencyDisplayFormat.applyEdit(old: old, range: NSRange(location: location, length: length),
                                        replacement: replacement, currency: currency)
    }

    /// 小q 的重現案例：₩10,000，游標在「10,」後面輸入 5、7 → 1,057,000。
    func testInsertInMiddleKeepsCaretLogical() throws {
        let first = try XCTUnwrap(edit("10,000", at: 3, with: "5"))
        XCTAssertEqual(first, CurrencyDisplayFormat.Edit(text: "105,000", caret: 3))
        let second = edit(first.text, at: first.caret, with: "7")
        XCTAssertEqual(second, CurrencyDisplayFormat.Edit(text: "1,057,000", caret: 5))
    }

    func testInsertAtFrontAndAtEnd() {
        XCTAssertEqual(edit("8,000", at: 0, with: "5"), CurrencyDisplayFormat.Edit(text: "58,000", caret: 1))
        XCTAssertEqual(edit("8,000", at: 5, with: "1"), CurrencyDisplayFormat.Edit(text: "80,001", caret: 6))
    }

    func testBackspaceNextToCommaDeletesTheDigitBeforeIt() {
        // 「10,000」游標在逗號右邊（offset 3）按倒退：range 只含逗號（offset 2）
        XCTAssertEqual(edit("10,000", at: 2, length: 1, with: ""), CurrencyDisplayFormat.Edit(text: "1,000", caret: 1))
    }

    func testBackspaceOfDigitRegroupsAndKeepsCaret() {
        // 「32,743」刪掉中間的 7（range 3..4）→ 3,243，游標留在 3 之後的邏輯位置
        let result = edit("32,743", at: 3, length: 1, with: "")
        XCTAssertEqual(result, CurrencyDisplayFormat.Edit(text: "3,243", caret: 3))
        // 「327,43」殘留逗號案例仍會重排
        XCTAssertEqual(edit("327,430", at: 6, length: 1, with: "")?.text, "32,743")
    }

    func testSelectionOverwrite() {
        // 選取「,00」（offset 1..4）改打 9 → 「1,000」→「190」
        XCTAssertEqual(edit("1,000", at: 1, length: 3, with: "9"), CurrencyDisplayFormat.Edit(text: "190", caret: 2))
    }

    func testPasteWithinLimitKeepsCaretAtEnd() {
        let result = edit("", at: 0, with: "₩1,234,567,890원")
        XCTAssertEqual(result?.text, "1,234,567,890")   // 剛好 10 位
        XCTAssertEqual(result?.caret, 13)
    }

    func testPasteBeyondLimitIsRejectedEntirely() {
        XCTAssertNil(edit("", at: 0, with: "12345678901"))            // 11 位
        XCTAssertNil(edit("1,000", at: 5, with: "12345678901"))
    }

    /// 回歸：已滿 10 位時在中間插入，不能默默吃掉最後一位（9,111,111,000 → 9,111,112,100）。
    func testInsertInMiddleWhenFullIsRejectedNotTruncated() {
        XCTAssertNil(edit("9,111,111,000", at: 9, with: "2"))
        XCTAssertNil(edit("9,111,111,000", at: 13, with: "5"))        // 尾端也拒絕
        // 刪一位後又可以輸入
        XCTAssertNotNil(edit("9,111,111,00", at: 12, with: "5"))
    }

    func testLeadingZeroDoesNotCountTowardKRWLimit() {
        XCTAssertEqual(edit("9,111,111,000", at: 0, with: "0")?.text, "9,111,111,000")
    }

    // MARK: - 台幣小數與小數點

    func testTWDThirdDecimalIsRejected() {
        XCTAssertNil(edit("12.34", at: 5, with: "5", .twd))
        XCTAssertNotNil(edit("12.3", at: 4, with: "5", .twd))
        XCTAssertNil(edit("1.5", at: 3, with: ".", .twd))          // 第二個小數點
        XCTAssertEqual(edit("12.34", at: 0, with: "5", .twd)?.text, "512.34")
    }

    func testTWDLeadingDotBecomesZeroDot() {
        XCTAssertEqual(edit("", at: 0, with: ".", .twd), CurrencyDisplayFormat.Edit(text: "0.", caret: 2))
        XCTAssertEqual(edit("0.", at: 2, with: "5", .twd), CurrencyDisplayFormat.Edit(text: "0.5", caret: 3))
    }

    func testTWDTwelveCharacterLimitIsRejectedNotTruncated() {
        XCTAssertNil(edit("123456789012", at: 6, with: "9", .twd))
        XCTAssertNotNil(edit("12345678901", at: 11, with: "2", .twd))
        XCTAssertNil(edit("1,234,567,890.1", at: 15, with: "2", .twd)) // 12 字元含小數點已滿
    }

    func testTWDDecimalsKeepCaretAroundDot() {
        // 「1,200.5」在小數點後面插入 7 → 1,200.75
        XCTAssertEqual(edit("1,200.5", at: 6, with: "7", .twd), CurrencyDisplayFormat.Edit(text: "1,200.75", caret: 7))
        // 在小數點前插入 3 → 12,300.5，游標在 3 後面
        XCTAssertEqual(edit("1,200.5", at: 1, with: "3", .twd), CurrencyDisplayFormat.Edit(text: "13,200.5", caret: 2))
        // 第二個小數點整個拒絕
        XCTAssertNil(edit("1.5", at: 3, with: ".", .twd))
    }

    func testKRWDotIsIgnoredAndCaretStays() {
        XCTAssertEqual(edit("8,000", at: 1, with: "."), CurrencyDisplayFormat.Edit(text: "8,000", caret: 1))
    }

    // MARK: - 已超過上限的既有值（切換換算、舊帳、辨識帶進來）

    /// 台幣 111,111,115,123 切到韓元會顯示 13 位，超過 10 位上限；仍要能刪、能改。
    func testOverLimitValueCanBeDeletedFromEnd() {
        let over = "111,111,115,123"                       // 12 位，KRW 上限 10
        let result = edit(over, at: 14, length: 1, with: "")
        XCTAssertEqual(result?.text, "11,111,111,512")
    }

    func testOverLimitValueCanBeDeletedInMiddle() {
        XCTAssertEqual(edit("111,111,115,123", at: 4, length: 1, with: "")?.text, "11,111,115,123")
    }

    func testOverLimitOverwriteWithSameOrShorterIsAllowed() {
        XCTAssertEqual(edit("111,111,115,123", at: 0, length: 1, with: "9")?.text, "911,111,115,123")   // 等長
        XCTAssertNotNil(edit("111,111,115,123", at: 0, length: 3, with: "9"))                              // 更短
    }

    func testOverLimitStillRejectsLongerInput() {
        XCTAssertNil(edit("111,111,115,123", at: 15, with: "9"))
        XCTAssertNil(edit("111,111,115,123", at: 3, with: "99"))
    }

    func testOverLimitDeleteDoesNotTruncateDigits() {
        // 超限狀態下刪一位後仍是 13 位：不可被截成 10 位
        let result = edit("11,111,111,115,123", at: 17, length: 1, with: "")
        XCTAssertEqual(result?.text, "1,111,111,111,512")
    }

    func testOverLimitReturnsToNormalOnceWithinLimit() {
        // 11 位刪到 10 位後，再輸入又受上限管
        let ten = edit("11,111,111,111", at: 13, length: 1, with: "")?.text
        XCTAssertEqual(ten, "1,111,111,111")
        XCTAssertNil(edit(ten ?? "", at: 13, with: "5"))
    }
}
