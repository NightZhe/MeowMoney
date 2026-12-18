import XCTest
import SwiftData
@testable import MeowMoney

final class ExpenseOriginalAmountTests: XCTestCase {
    func testNewFieldsDefaultToNil() {
        let e = Expense(amount: 120, category: .food)
        XCTAssertNil(e.originalAmount)
        XCTAssertNil(e.originalCurrencyCode)
        XCTAssertNil(e.exchangeRate)
        XCTAssertNil(e.originalCurrency)
    }

    func testExistingCallSitesStillCompile() {
        let e = Expense(amount: 50, category: .transport, note: "x", date: Date(),
                        isIncome: true, transcript: "t")
        XCTAssertEqual(e.amount, 50)
        XCTAssertTrue(e.isIncome)
    }

    func testInitWithOriginalAmount() {
        let e = Expense(amount: 195, category: .food,
                        originalAmount: 8000, originalCurrencyCode: "KRW",
                        exchangeRate: Decimal(string: "0.024432")!)
        XCTAssertEqual(e.originalAmount, 8000)
        XCTAssertEqual(e.originalCurrency, .krw)
        XCTAssertEqual(e.exchangeRate, Decimal(string: "0.024432")!)
    }

    func testUnknownCurrencyCodeYieldsNilCurrency() {
        let e = Expense(amount: 1, category: .food, originalAmount: 5,
                        originalCurrencyCode: "XXX", exchangeRate: 1)
        XCTAssertNil(e.originalCurrency)
    }

    @MainActor
    func testPersistsAndLoadsInMemoryStore() throws {
        let container = try ModelContainer(
            for: Expense.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = container.mainContext
        ctx.insert(Expense(amount: 195, category: .food,
                           originalAmount: 8000, originalCurrencyCode: "KRW",
                           exchangeRate: Decimal(string: "0.024432")!))
        ctx.insert(Expense(amount: 100, category: .food))
        try ctx.save()
        let all = try ctx.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.amount)]))
        XCTAssertEqual(all.count, 2)
        XCTAssertNil(all[0].originalAmount)
        XCTAssertEqual(all[1].originalAmount, 8000)
        XCTAssertEqual(all[1].exchangeRate, Decimal(string: "0.024432")!)
    }

    // MARK: - 單一入口

    func testSetTWDAmountClearsOriginalFields() {
        let e = Expense(amount: 195, category: .food,
                        originalAmount: 8000, originalCurrencyCode: "KRW",
                        exchangeRate: Decimal(string: "0.024432")!)
        e.setTWDAmount(300)
        XCTAssertEqual(e.amount, 300)
        XCTAssertNil(e.originalAmount)
        XCTAssertNil(e.originalCurrencyCode)
        XCTAssertNil(e.exchangeRate)
    }

    func testSetTWDAmountOnPlainExpense() {
        let e = Expense(amount: 100, category: .food)
        e.setTWDAmount(120)
        XCTAssertEqual(e.amount, 120)
        XCTAssertNil(e.originalAmount)
    }

    // MARK: - 完整精度、編輯不漂移

    @MainActor
    func testFullPrecisionRateSurvivesSaveAndRebuildWithoutDrift() throws {
        // 故意用很多位小數，且讓 原額×匯率 落在 .5 邊界附近：四位小數的匯率會算出不同整數
        let precise = Decimal(string: "0.02443157")!
        let rate = ExchangeRate(currency: .krw, twdPerUnit: precise, asOf: nil, nextUpdateAt: nil)
        var input = CurrencyAmountInput(rates: [.krw: rate])
        input.setDisplayCurrency(.krw)
        input.userEdited("20465")        // 20465 * 0.02443157 = 500.0 附近
        guard case .success(let saved) = input.savedAmount() else { return XCTFail() }

        let container = try ModelContainer(
            for: Expense.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let ctx = container.mainContext
        ctx.insert(Expense(amount: saved.twdAmount, category: .food,
                           originalAmount: saved.originalAmount,
                           originalCurrencyCode: saved.originalCurrencyCode,
                           exchangeRate: saved.exchangeRate))
        try ctx.save()
        let loaded = try XCTUnwrap(try ctx.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(loaded.exchangeRate, precise, "匯率不可被截成四位")

        let rebuilt = CurrencyAmountInput(expense: loaded, currentRates: [:])
        guard case .success(let again) = rebuilt.savedAmount() else { return XCTFail() }
        XCTAssertEqual(again.twdAmount, saved.twdAmount)
        XCTAssertEqual(again.originalAmount, saved.originalAmount)
        XCTAssertEqual(again.exchangeRate, precise)

        // 對照：若匯率被截成四位（0.0244），結果會不同——證明這個測試真的在防漂移
        XCTAssertNotEqual(CurrencyConverter.twdAmount(fromForeign: 20465, rate: Decimal(string: "0.0244")!),
                          saved.twdAmount)
    }
}
