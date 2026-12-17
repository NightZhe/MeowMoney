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
}
