import Foundation

/// 存檔時要寫進 `Expense` 的金額資訊。
struct SavedAmount: Equatable {
    /// 台幣金額（帳本統計用）。基準為外幣時一定是 > 0 的整數元。
    let twdAmount: Decimal
    /// 基準為外幣時的原額；基準為台幣時 nil。
    let originalAmount: Decimal?
    let originalCurrencyCode: String?
    /// 1 單位外幣 = 多少台幣。
    let exchangeRate: Decimal?
}

enum AmountEntryError: Error, Equatable {
    /// 沒填。
    case empty
    /// 不是合法正數（含 0、負數、非數字、韓元帶小數、小數位過多）。
    case invalid
    /// 外幣換成台幣四捨五入後是 0 元，不能存（畫面提示「金額太小」）。
    case tooSmall
    /// 基準是外幣但手上沒有匯率（正常流程不會發生，防禦用）。
    case noRate
}

/// 金額欄的雙幣別狀態模型（純值型別、無 UI 相依、可單元測試）。
///
/// 規則：
/// - 「基準」＝使用者最後親手輸入的幣別＋文字。切換顯示幣別只換顯示，不動基準，
///   所以來回切換不會漂移。在某個幣別下改了文字，那個幣別才成為新基準。
/// - 存檔金額一律台幣整數元（half-up）；基準是外幣才會帶原額、代碼、匯率。
/// - 編輯有外幣原額的舊帳：用該筆存的匯率（`isRatePinned`），後來才到的新匯率不會覆蓋。
struct CurrencyAmountInput: Equatable {
    private(set) var baseCurrency: Currency
    /// 基準的原始文字（使用者打的字，不重新格式化，避免打字中被改掉）。
    private(set) var baseText: String
    private(set) var displayCurrency: Currency
    private(set) var rates: [Currency: ExchangeRate]
    /// true＝匯率來自舊帳，不接受 `updateRates` 覆蓋。
    private(set) var isRatePinned: Bool

    // MARK: 建構

    /// 新增一筆：空白、台幣基準。
    init(rates: [Currency: ExchangeRate] = [:]) {
        self.baseCurrency = .twd
        self.baseText = ""
        self.displayCurrency = .twd
        self.rates = rates
        self.isRatePinned = false
    }

    /// 從台幣金額開始（例如語音解析出的金額）。nil＝空白。
    init(twdAmount: Decimal?, rates: [Currency: ExchangeRate] = [:]) {
        self.init(rates: rates)
        if let twdAmount { baseText = Money.string(twdAmount) }
    }

    /// 編輯既有帳目。有外幣原額＋匯率的，以外幣為基準並釘住當時匯率；否則以台幣為基準。
    /// `currentRates` 是今天的匯率（可為空），只在沒有被釘住時使用。
    init(expense: Expense, currentRates: [Currency: ExchangeRate] = [:]) {
        if let currency = expense.originalCurrency, currency != .home,
           let original = expense.originalAmount, original > 0,
           let rate = expense.exchangeRate, rate > 0 {
            self.baseCurrency = currency
            self.baseText = Money.string(original, in: currency)
            self.displayCurrency = currency
            // 釘住：只含這筆當時的匯率。其他幣別的今日匯率照用，但這個幣別不可被換掉。
            var merged = currentRates
            merged[currency] = ExchangeRate(currency: currency, twdPerUnit: rate, asOf: nil, nextUpdateAt: nil)
            self.rates = merged
            self.isRatePinned = true
        } else {
            self.baseCurrency = .twd
            self.baseText = Money.string(expense.amount)
            self.displayCurrency = .twd
            self.rates = currentRates
            self.isRatePinned = false
        }
    }

    // MARK: 讀取

    /// 輸入框現在該顯示的文字。
    var displayText: String {
        if displayCurrency == baseCurrency { return baseText }
        return convertedText(in: displayCurrency)
    }

    /// 基準金額換成指定幣別的數值。基準文字空白／不合法／缺匯率時 nil。
    func convertedValue(in currency: Currency) -> Decimal? {
        guard let base = Self.parse(baseText, currency: baseCurrency) else { return nil }
        return CurrencyConverter.convert(base, from: baseCurrency, to: currency, rates: rates)
    }

    /// 同上，格式化成文字（無符號）。換不出來回傳空字串。
    func convertedText(in currency: Currency) -> String {
        guard let v = convertedValue(in: currency) else { return "" }
        return Money.string(v, in: currency)
    }

    /// 這個幣別現在能不能顯示（台幣永遠可以；外幣需要匯率）。
    func canDisplay(_ currency: Currency) -> Bool {
        currency == .home || currency == baseCurrency || rates[currency] != nil
    }

    // MARK: 變更

    /// 切換顯示幣別。缺匯率時不切並回傳 false（畫面應顯示「暫時無法使用／重試」）。
    @discardableResult
    mutating func setDisplayCurrency(_ currency: Currency) -> Bool {
        guard canDisplay(currency) else { return false }
        displayCurrency = currency
        return true
    }

    /// 使用者改了輸入框文字：目前顯示的幣別成為新基準。
    /// 文字與目前顯示的完全相同（例如 binding 原樣寫回）時不動作，避免誤把推導值當成基準。
    mutating func userEdited(_ text: String) {
        if text == displayText { return }
        baseCurrency = displayCurrency
        baseText = text
    }

    /// 匯率更新（例如 `ExchangeRateStore` 抓到了新資料）。釘住時忽略。
    mutating func updateRates(_ newRates: [Currency: ExchangeRate]) {
        guard !isRatePinned else { return }
        rates = newRates
    }

    // MARK: 存檔

    func savedAmount() -> Result<SavedAmount, AmountEntryError> {
        let trimmed = baseText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .failure(.empty) }
        guard let base = Self.parse(baseText, currency: baseCurrency), base > 0 else {
            return .failure(.invalid)
        }
        if baseCurrency == .home {
            return .success(SavedAmount(twdAmount: base, originalAmount: nil,
                                        originalCurrencyCode: nil, exchangeRate: nil))
        }
        guard let rate = rates[baseCurrency]?.twdPerUnit, rate > 0 else { return .failure(.noRate) }
        let twd = CurrencyConverter.twdAmount(fromForeign: base, rate: rate)
        guard twd > 0 else { return .failure(.tooSmall) }
        return .success(SavedAmount(twdAmount: twd, originalAmount: base,
                                    originalCurrencyCode: baseCurrency.code, exchangeRate: rate))
    }

    // MARK: 解析

    /// 只收 `數字[.數字]`，允許千分位逗號與前後空白；小數位不得超過幣別上限。
    /// 負號、科學記號、其他字元一律 nil。
    static func parse(_ text: String, currency: Currency) -> Decimal? {
        let cleaned = text.replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        let parts = cleaned.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard let intPart = parts.first, !intPart.isEmpty,
              intPart.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        if parts.count == 2 {
            let frac = parts[1]
            guard frac.allSatisfy({ $0.isASCII && $0.isNumber }),
                  frac.count <= currency.maxInputFractionDigits else { return nil }
        }
        return Decimal(string: cleaned)
    }
}
