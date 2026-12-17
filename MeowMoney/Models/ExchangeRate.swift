import Foundation

/// 一個外幣對台幣的匯率：1 單位外幣 = `twdPerUnit` 台幣。
struct ExchangeRate: Codable, Equatable {
    let currency: Currency
    /// 1 單位外幣可換多少台幣（Decimal，不經過 Double 運算）。
    let twdPerUnit: Decimal
    /// 資料來源標示的更新時間（API 的 time_last_update_unix）。畫面顯示「匯率日期」用這個。
    /// 從舊帳還原的匯率（只存了數字）沒有這個值。
    let asOf: Date?
    /// 來源預告的下次更新時間（time_next_update_unix），快取過期判斷用。
    let nextUpdateAt: Date?

    init(currency: Currency, twdPerUnit: Decimal, asOf: Date?, nextUpdateAt: Date?) {
        self.currency = currency
        self.twdPerUnit = twdPerUnit
        self.asOf = asOf
        self.nextUpdateAt = nextUpdateAt
    }

    // Decimal 走 JSON number 會經 Double 而失真，快取一律用字串存。
    private enum CodingKeys: String, CodingKey { case currency, twdPerUnit, asOf, nextUpdateAt }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        currency = try c.decode(Currency.self, forKey: .currency)
        let text = try c.decode(String.self, forKey: .twdPerUnit)
        guard let value = Decimal(string: text), value > 0 else {
            throw DecodingError.dataCorruptedError(forKey: .twdPerUnit, in: c, debugDescription: "bad rate")
        }
        twdPerUnit = value
        asOf = try c.decodeIfPresent(Date.self, forKey: .asOf)
        nextUpdateAt = try c.decodeIfPresent(Date.self, forKey: .nextUpdateAt)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(currency, forKey: .currency)
        try c.encode("\(twdPerUnit)", forKey: .twdPerUnit)
        try c.encodeIfPresent(asOf, forKey: .asOf)
        try c.encodeIfPresent(nextUpdateAt, forKey: .nextUpdateAt)
    }
}

// MARK: - 換算（純函式，全程 Decimal）

enum CurrencyConverter {
    /// 四捨五入（half-up，正數即「五入」）到指定小數位。
    static func round(_ value: Decimal, scale: Int = 0) -> Decimal {
        var v = value
        var out = Decimal()
        NSDecimalRound(&out, &v, scale, .plain)
        return out
    }

    /// 外幣 -> 台幣整數元。
    static func twdAmount(fromForeign amount: Decimal, rate: Decimal) -> Decimal {
        round(amount * rate, scale: Currency.twd.fractionDigits)
    }

    /// 台幣 -> 外幣整數單位（韓元）。
    static func foreignAmount(fromTWD amount: Decimal, rate: Decimal, in currency: Currency = .krw) -> Decimal {
        guard rate > 0 else { return 0 }
        return round(amount / rate, scale: currency.fractionDigits)
    }

    /// 任意兩幣別換算，以台幣為樞紐。缺少所需匯率回傳 nil。結果四捨五入到目標幣別的位數。
    static func convert(_ amount: Decimal, from: Currency, to: Currency,
                        rates: [Currency: ExchangeRate]) -> Decimal? {
        if from == to { return amount }
        var twd: Decimal
        if from == .home {
            twd = amount
        } else {
            guard let r = rates[from] else { return nil }
            twd = amount * r.twdPerUnit
        }
        if to == .home { return round(twd, scale: to.fractionDigits) }
        guard let r = rates[to], r.twdPerUnit > 0 else { return nil }
        return round(twd / r.twdPerUnit, scale: to.fractionDigits)
    }
}
