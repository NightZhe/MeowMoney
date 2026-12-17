import Foundation

/// 金額欄的「純顯示」格式化：匯率字串、更新天數文案、輸入過濾、千分位重排與游標換算。
/// 不做任何換算或存檔判斷（那些在 `CurrencyAmountInput`／`CurrencyConverter`），
/// 抽成獨立型別只是為了能單元測試。
enum CurrencyDisplayFormat {
    /// 台幣輸入字元上限（沿用舊行為：含小數點、不含千分位逗號）。
    static let twdInputMaxLength = 12
    /// 韓元輸入整數位數上限（設計規格 §1.3）。
    static let krwInputMaxDigits = 10
    /// 台幣輸入允許的小數位數上限（與 `Currency.maxInputFractionDigits` 一致，輸入層就擋）。
    static let twdInputMaxFractionDigits = Currency.twd.maxInputFractionDigits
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

    /// 「N 天前更新」。天數由 `ExchangeRate.daysBehind(now:)` 提供，這裡只負責文案。
    static func ageText(days: Int) -> String { "\(days) 天前更新" }

    // MARK: - 輸入過濾與千分位

    /// 過濾後、尚未加千分位的純文字（只含數字與至多一個小數點）。
    /// - 台幣：數字與第一個「.」，上限 12 個字元（含小數點）。
    /// - 韓元：只留數字、去前導 0、最多 10 位；「.」鍵無作用。
    static func keptText(_ raw: String, for currency: Currency) -> String {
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
            // 開頭就打「.」視為「0.」，不讓畫面停在一個存不了的「.5」。
            return kept.hasPrefix(".") ? "0" + kept : kept
        }
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        while digits.count > 1, digits.first == "0" { digits.removeFirst() }
        return String(digits.prefix(krwInputMaxDigits))
    }

    /// 這次輸入（含貼上）結果是否在該幣別的上限內。超過就整個拒絕，不默默截斷。
    /// - 台幣：最多 12 個字元（數字加小數點）、至多一個小數點、小數最多 2 位。
    /// - 韓元：去前導 0 後最多 10 位；「.」與其他字元不算內容（直接忽略）。
    static func isAcceptable(_ raw: String, for currency: Currency) -> Bool {
        if currency == .home {
            let kept = raw.filter { ($0.isASCII && $0.isNumber) || $0 == "." }
            if kept.count > twdInputMaxLength { return false }
            let parts = kept.split(separator: ".", omittingEmptySubsequences: false)
            if parts.count > 2 { return false }
            if parts.count == 2, parts[1].count > twdInputMaxFractionDigits { return false }
            return true
        }
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        while digits.count > 1, digits.first == "0" { digits.removeFirst() }
        return digits.count <= krwInputMaxDigits
    }

    /// 把鍵盤送進來的文字整理成該幣別該有的樣子；每次輸入／刪除都會重排千分位
    /// （例：刪掉一位後的「327,43」會變成「32,743」）。整數部分加逗號，小數照打。
    static func sanitized(_ raw: String, for currency: Currency) -> String {
        let kept = keptText(raw, for: currency)
        let parts = kept.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        let integer = grouped(String(parts.first ?? ""))
        return parts.count == 2 ? integer + "." + parts[1] : integer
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

    // MARK: - 編輯與游標

    /// 一次編輯的結果：新文字與游標位置（UTF-16 偏移，與 `UITextField` 的 offset 一致）。
    struct Edit: Equatable {
        let text: String
        let caret: Int
    }

    /// 在 `old` 的 `range`（UTF-16 範圍）以 `replacement` 取代後，回傳重排千分位的新文字，
    /// 並把游標放在「邏輯上正確」的位置：游標左邊的有效字元（數字、小數點）個數不變，
    /// 重排加減的逗號不算。這樣在任何位置插入、刪除、選取覆蓋、貼上都不會讓游標跳到最尾。
    ///
    /// 超過位數／小數上限時回傳 nil：呼叫方整個拒絕這次輸入，原文字與游標都不動。
    ///
    /// 特例：只刪到一個逗號（例如游標在逗號右邊按倒退）時，改成刪掉逗號左邊那個數字，
    /// 否則逗號會被重排補回來、看起來像鍵壞了。
    static func applyEdit(old: String, range: NSRange, replacement: String, currency: Currency) -> Edit? {
        let ns = old as NSString
        var range = range
        if range.location + range.length > ns.length {
            range = NSRange(location: min(range.location, ns.length), length: 0)
        }
        if replacement.isEmpty, range.length > 0,
           !ns.substring(with: range).contains(where: { $0 != "," }) {
            // 只選到逗號：往左多吃一個有效字元。
            var start = range.location
            while start > 0, ns.substring(with: NSRange(location: start - 1, length: 1)) == "," { start -= 1 }
            if start > 0 { range = NSRange(location: start - 1, length: range.location + range.length - (start - 1)) }
        }

        let prefix = ns.substring(to: range.location)
        let suffix = ns.substring(from: range.location + range.length)
        guard isAcceptable(prefix + replacement + suffix, for: currency) else { return nil }
        let formatted = sanitized(prefix + replacement + suffix, for: currency)
        let keptTotal = keptText(prefix + replacement + suffix, for: currency).count
        let keptLeft = min(keptText(prefix + replacement, for: currency).count, keptTotal)
        return Edit(text: formatted, caret: offset(in: formatted, afterKept: keptLeft))
    }

    /// 在 `formatted` 裡，游標緊接在第 `kept` 個有效字元（非逗號）之後的 UTF-16 偏移。
    /// 有效字元為 0 個時回 0。
    static func offset(in formatted: String, afterKept kept: Int) -> Int {
        if kept <= 0 { return 0 }
        var seen = 0
        var position = 0
        for ch in formatted {
            position += ch.utf16.count
            if ch != "," {
                seen += 1
                if seen == kept { return position }
            }
        }
        return position
    }
}
