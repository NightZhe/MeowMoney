import Foundation
import SwiftData

/// 一筆帳。金額一律存正數，用 `isIncome` 區分收支。
@Model
final class Expense {
    var amount: Decimal = Decimal(0)
    var categoryRaw: String = ExpenseCategory.other.rawValue
    var note: String = ""
    var date: Date = Date()
    var isIncome: Bool = false
    /// 語音原文，之後要調整解析規則時可以回頭看使用者實際怎麼說。
    var transcript: String = ""
    var createdAt: Date = Date()

    // MARK: 外幣原額（2026-12 加入；皆為選填，既有資料遷移後維持 nil）
    // 基準是台幣時三者皆 nil；基準是外幣（目前只有韓元）時三者同時有值。
    // `amount` 永遠是台幣整數元，統計一律用它。

    /// 使用者輸入的外幣原額，例：8000（韓元）。
    var originalAmount: Decimal?
    /// 外幣的 ISO 代碼，例："KRW"。
    var originalCurrencyCode: String?
    /// 存檔當時的匯率：1 單位外幣 = 多少台幣。編輯舊帳時用這個，不是今天的匯率。
    var exchangeRate: Decimal?

    init(
        amount: Decimal,
        category: ExpenseCategory,
        note: String = "",
        date: Date = Date(),
        isIncome: Bool = false,
        transcript: String = "",
        originalAmount: Decimal? = nil,
        originalCurrencyCode: String? = nil,
        exchangeRate: Decimal? = nil
    ) {
        self.amount = amount
        self.categoryRaw = category.rawValue
        self.note = note
        self.date = date
        self.isIncome = isIncome
        self.transcript = transcript
        self.createdAt = Date()
        self.originalAmount = originalAmount
        self.originalCurrencyCode = originalCurrencyCode
        self.exchangeRate = exchangeRate
    }

    /// 【單一入口】直接改台幣金額（例如明細頁「重新解析→套用」）時一律走這裡：
    /// 設定台幣金額，同時清掉韓元原額／幣別代碼／匯率，避免台幣與原額對不上。
    /// 只改 `amount` 而不清原額是 bug。
    func setTWDAmount(_ newAmount: Decimal) {
        amount = newAmount
        originalAmount = nil
        originalCurrencyCode = nil
        exchangeRate = nil
    }

    /// 原額的幣別；沒有原額或代碼不認得時為 nil。
    var originalCurrency: Currency? {
        originalCurrencyCode.flatMap { Currency(code: $0) }
    }

    var category: ExpenseCategory {
        get { ExpenseCategory(rawValue: categoryRaw) ?? .other }
        set { categoryRaw = newValue.rawValue }
    }

    /// 帶正負號的金額，做加總用。
    var signedAmount: Decimal {
        isIncome ? amount : -amount
    }

    /// 顯示用標題：有備註就用正規化後的備註，否則用分類名。
    /// 備註來自語音辨識，可能含首尾空白或內部連續換行/空白，正規化後再顯示
    /// 才不會讓 `lineLimit(1)` 的列表列出現擠壓或空白行。
    var displayTitle: String {
        let normalizedNote = Expense.normalizedDisplayText(note)
        return normalizedNote.isEmpty ? category.title : normalizedNote
    }

    /// 把文字的首尾空白去掉，並把內部連續的換行/空白 collapse 成單一半形空格。
    /// 純函式，無失敗情況。
    static func normalizedDisplayText(_ text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
