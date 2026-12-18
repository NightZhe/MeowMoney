import XCTest
@testable import MeowMoney

final class CurrencyAmountInputTests: XCTestCase {
    private let krwRate = ExchangeRate(currency: .krw, twdPerUnit: Decimal(string: "0.024432")!,
                                       asOf: Date(timeIntervalSince1970: 1_766_000_000), nextUpdateAt: nil)
    private var rates: [Currency: ExchangeRate] { [.krw: krwRate] }

    private func savedOK(_ s: CurrencyAmountInput, file: StaticString = #filePath, line: UInt = #line) -> SavedAmount? {
        if case .success(let v) = s.savedAmount() { return v }
        XCTFail("expected success, got \(s.savedAmount())", file: file, line: line)
        return nil
    }

    // MARK: - 基準與切換

    func testTypeKRWThenSwitchToTWDShowsConverted() {
        var s = CurrencyAmountInput(rates: rates)
        XCTAssertTrue(s.setDisplayCurrency(.krw))
        s.userEdited("8000")
        XCTAssertEqual(s.baseCurrency, .krw)
        XCTAssertTrue(s.setDisplayCurrency(.twd))
        XCTAssertEqual(s.displayText, "195")
        XCTAssertEqual(s.baseCurrency, .krw, "切換只換顯示，不換基準")
        XCTAssertEqual(s.baseText, "8000")
    }

    func testRoundTripDoesNotDrift() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8000")
        for _ in 0..<50 {
            s.setDisplayCurrency(.twd)
            s.setDisplayCurrency(.krw)
        }
        XCTAssertEqual(s.displayText, "8000")
        XCTAssertEqual(savedOK(s)?.originalAmount, 8000)
        XCTAssertEqual(savedOK(s)?.twdAmount, 195)
    }

    func testTWDBaseRoundTripDoesNotDrift() {
        var s = CurrencyAmountInput(rates: rates)
        s.userEdited("195")
        s.setDisplayCurrency(.krw)
        XCTAssertEqual(s.displayText, "7,981")
        s.setDisplayCurrency(.twd)
        XCTAssertEqual(s.displayText, "195")
        XCTAssertEqual(savedOK(s)?.twdAmount, 195)
        XCTAssertNil(savedOK(s)?.originalAmount)
    }

    func testEditingDerivedCurrencyTransfersBase() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8000")
        s.setDisplayCurrency(.twd)          // 顯示 195（推導值）
        s.userEdited("200")                  // 在台幣下改數字 -> 台幣成為新基準
        XCTAssertEqual(s.baseCurrency, .twd)
        XCTAssertEqual(s.baseText, "200")
        s.setDisplayCurrency(.krw)
        XCTAssertEqual(s.displayText, "8,186")   // 200/0.024432 = 8185.98
        let saved = savedOK(s)
        XCTAssertEqual(saved?.twdAmount, 200)
        XCTAssertNil(saved?.originalAmount)
        XCTAssertNil(saved?.originalCurrencyCode)
        XCTAssertNil(saved?.exchangeRate)
    }

    func testSameTextEchoDoesNotTransferBase() {
        // SwiftUI 的 binding 可能把顯示中的文字原樣寫回；不可因此換基準
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8000")
        s.setDisplayCurrency(.twd)
        s.userEdited(s.displayText)
        XCTAssertEqual(s.baseCurrency, .krw)
        XCTAssertEqual(s.baseText, "8000")
    }

    func testTypingKeepsRawTextAndIgnoresCommas() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8,000")
        XCTAssertEqual(s.displayText, "8,000")
        XCTAssertEqual(savedOK(s)?.originalAmount, 8000)
    }

    func testOtherCurrencyValue() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8000")
        XCTAssertEqual(s.convertedValue(in: .twd), 195)
        XCTAssertEqual(s.convertedValue(in: .krw), 8000)
        XCTAssertEqual(s.convertedText(in: .twd), "195")
    }

    // MARK: - 存檔

    func testSaveKRWBase() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("8000")
        let saved = savedOK(s)
        XCTAssertEqual(saved?.twdAmount, 195)
        XCTAssertEqual(saved?.originalAmount, 8000)
        XCTAssertEqual(saved?.originalCurrencyCode, "KRW")
        XCTAssertEqual(saved?.exchangeRate, Decimal(string: "0.024432")!)
    }

    func testSaveTWDBaseHasNoOriginal() {
        var s = CurrencyAmountInput(rates: [:])
        s.userEdited("120")
        let saved = savedOK(s)
        XCTAssertEqual(saved?.twdAmount, 120)
        XCTAssertNil(saved?.originalAmount)
    }

    func testSaveTooSmall() {
        var s = CurrencyAmountInput(rates: rates)
        s.setDisplayCurrency(.krw)
        s.userEdited("10")
        XCTAssertEqual(s.savedAmount(), .failure(.tooSmall))
        s.userEdited("20")   // 0.48 -> 0
        XCTAssertEqual(s.savedAmount(), .failure(.tooSmall))
        s.userEdited("21")   // 0.513 -> 1
        XCTAssertEqual(savedOK(s)?.twdAmount, 1)
    }

    func testSaveEmptyAndInvalid() {
        var s = CurrencyAmountInput(rates: rates)
        XCTAssertEqual(s.savedAmount(), .failure(.empty))
        s.userEdited("   ")
        XCTAssertEqual(s.savedAmount(), .failure(.empty))
        s.userEdited("abc")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid))
        s.userEdited("0")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid))
        s.userEdited("-5")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid))
        s.userEdited("1e3")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid))
        s.userEdited("12.345")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid))
        s.setDisplayCurrency(.krw)
        s.userEdited("8000.5")
        XCTAssertEqual(s.savedAmount(), .failure(.invalid), "韓元沒有小數")
    }

    func testTWDDecimalKeptAsTypedForExistingBehaviour() {
        var s = CurrencyAmountInput(rates: [:])
        s.userEdited("12.5")
        XCTAssertEqual(savedOK(s)?.twdAmount, Decimal(string: "12.5")!)
    }

    // MARK: - 無匯率

    func testCannotSwitchToForeignWithoutRate() {
        var s = CurrencyAmountInput(rates: [:])
        s.userEdited("100")
        XCTAssertFalse(s.canDisplay(.krw))
        XCTAssertFalse(s.setDisplayCurrency(.krw))
        XCTAssertEqual(s.displayCurrency, .twd)
        XCTAssertTrue(s.canDisplay(.twd))
    }

    func testRateArrivingLaterEnablesSwitch() {
        var s = CurrencyAmountInput(rates: [:])
        s.userEdited("195")
        s.updateRates(rates)
        XCTAssertTrue(s.setDisplayCurrency(.krw))
        XCTAssertEqual(s.displayText, "7,981")
    }

    // MARK: - 編輯舊帳

    func testEditOldKRWExpenseUsesStoredRateNotToday() {
        let old = Expense(amount: 195, category: .food,
                          originalAmount: 8000, originalCurrencyCode: "KRW",
                          exchangeRate: Decimal(string: "0.02")!)   // 當時 0.02（今天是 0.024432）
        // 注意：存的台幣金額刻意與重算不同，驗證「顯示的是存的匯率算出的值」
        var s = CurrencyAmountInput(expense: old, currentRates: rates)
        XCTAssertEqual(s.displayCurrency, .krw)
        XCTAssertEqual(s.displayText, "8,000")
        XCTAssertTrue(s.isRatePinned)
        s.setDisplayCurrency(.twd)
        XCTAssertEqual(s.displayText, "160")           // 8000 * 0.02
        s.updateRates(rates)                           // 新匯率到了也不可動
        XCTAssertEqual(s.displayText, "160")
        XCTAssertEqual(savedOK(s)?.exchangeRate, Decimal(string: "0.02")!)
        XCTAssertEqual(savedOK(s)?.twdAmount, 160)
    }

    func testEditOldTWDExpenseUsesCurrentRates() {
        let old = Expense(amount: 195, category: .food)
        var s = CurrencyAmountInput(expense: old, currentRates: rates)
        XCTAssertEqual(s.displayCurrency, .twd)
        XCTAssertEqual(s.displayText, "195")
        XCTAssertFalse(s.isRatePinned)
        s.setDisplayCurrency(.krw)
        XCTAssertEqual(s.displayText, "7,981")
    }

    func testEditOldKRWExpenseWithMissingRateFallsBackToTWD() {
        let broken = Expense(amount: 195, category: .food,
                             originalAmount: 8000, originalCurrencyCode: "KRW", exchangeRate: nil)
        let s = CurrencyAmountInput(expense: broken, currentRates: [:])
        XCTAssertEqual(s.baseCurrency, .twd)
        XCTAssertEqual(s.displayText, "195")
    }

    func testInitFromTWDAmount() {
        var s = CurrencyAmountInput(twdAmount: 250, rates: rates)
        XCTAssertEqual(s.displayText, "250")
        s.setDisplayCurrency(.krw)
        XCTAssertEqual(s.displayText, "10,232")
        let none = CurrencyAmountInput(twdAmount: nil, rates: rates)
        XCTAssertEqual(none.displayText, "")
    }
}
