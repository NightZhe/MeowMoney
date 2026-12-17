import Foundation

/// 金額欄的「純顯示」格式化：匯率字串、更新時間文案、輸入過濾。
/// 不做任何換算或存檔判斷（那些在 `CurrencyAmountInput`／`CurrencyConverter`），
/// 抽成獨立型別只是為了能單元測試。
enum CurrencyDisplayFormat {
    /// 匯率更新超過幾天就用警示色標示並提供「重新取得」（設計規格 §3.8，PM 可調）。
    static let staleDayThreshold = 3
    /// 匯率資料幾天以上才在匯率列標示更新時間。
    static let showAgeDayThreshold = 2
    /// 台幣輸入字元上限（沿用舊行為：含小數點、不含千分位逗號）。
    static let twdInputMaxLength = 12
    /// 韓元輸入整數位數上限（設計規格 §1.3）。
    static let krwInputMaxDigits = 10
    /// 匯率顯示的小數位數（只用於顯示，儲存與計算用完整精度）。
    static let rateFractionDigits = 4

    /// 匯率的顯示字串，固定四位小數。例：0.0244
    static func rateString(_ rate: Decimal) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = rateFractionDigits
        f.maximumFractionDigits = rateFractionDigits
        return f.string(from: rate as NSDecimalNumber) ?? "0"
    }

    /// 兩個時間點相差幾個「日曆日」（不是 24 小時的倍數）。未來時間視為 0。
    static func daysSince(_ date: Date, now: Date, calendar: Calendar = .current) -> Int {
        let start = calendar.startOfDay(for: date)
        let end = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: start, to: end).day ?? 0
        return max(0, days)
    }

    /// 匯率列的更新時間文案。資料 ≤1 天不顯示（回 nil，匯率每日更新一次，沒有可行動的資訊）；
    /// ≥2 天才附「N 天前更新」。
    static func updatedText(asOf: Date, now: Date, calendar: Calendar = .current) -> String? {
        let days = daysSince(asOf, now: now, calendar: calendar)
        return days >= showAgeDayThreshold ? "\(days) 天前更新" : nil
    }

    static func isStale(asOf: Date, now: Date, calendar: Calendar = .current) -> Bool {
        daysSince(asOf, now: now, calendar: calendar) >= staleDayThreshold
    }

    /// 把鍵盤送進來的文字整理成該幣別該有的樣子；每次輸入／刪除都會重排千分位
    /// （例：刪掉一位後的「327,43」會變成「32,743」）。
    /// - 台幣：只留數字與一個小數點，整數部分加千分位，小數照打（最多幾位交給 `CurrencyAmountInput` 判斷）；
    ///   長度上限 12 個字元（不含逗號）。
    /// - 韓元：只留數字、去前導 0、最多 10 位、加千分位；「.」鍵無作用。
    static func sanitized(_ raw: String, for currency: Currency) -> String {
        if currency == .home {
            var kept = ""
            var seenDot = false
            for ch in raw {
                if ch.isASCII, ch.isNumber {
                    kept.append(ch)
                } else if ch == ".", !seenDot {
                    seenDot = true
                    kept.append(ch)
                }
            }
            kept = String(kept.prefix(twdInputMaxLength))
            let parts = kept.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
            let integer = grouped(String(parts.first ?? ""))
            return parts.count == 2 ? integer + "." + parts[1] : integer
        }
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        digits = String(digits.prefix(krwInputMaxDigits))
        while digits.count > 1, digits.first == "0" { digits.removeFirst() }
        return grouped(digits)
    }

    /// 純數字字串每三位加逗號。
    static func grouped(_ digits: String) -> String {
        var result = ""
        for (offset, char) in digits.reversed().enumerated() {
            if offset > 0, offset % 3 == 0 { result.append(",") }
            result.append(char)
        }
        return String(result.reversed())
    }
}
