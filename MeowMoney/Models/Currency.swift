import Foundation

/// 支援的幣別。帳本一律以台幣（`.twd`）統計，其他幣別都是「輸入／顯示用」的外幣。
/// 要加第三個幣別（例如日幣）：加一個 case，補 `code`／`symbol`／名稱／小數位，
/// 其餘換算、快取、狀態模型都以 `Currency` 為鍵，不需要動。
enum Currency: String, CaseIterable, Codable, Hashable {
    case twd = "TWD"
    case krw = "KRW"

    /// 帳本統計用的本位幣。
    static let home: Currency = .twd

    /// 所有需要匯率才能換算的外幣。
    static var foreign: [Currency] { allCases.filter { $0 != home } }

    init?(code: String) { self.init(rawValue: code.uppercased()) }

    /// ISO 4217 代碼，也是存進 `Expense.originalCurrencyCode` 的值。
    var code: String { rawValue }

    var symbol: String {
        switch self {
        case .twd: return "NT$"
        case .krw: return "₩"
        }
    }

    /// 正式名稱，例：「新台幣」「韓元」。
    var chineseName: String {
        switch self {
        case .twd: return "新台幣"
        case .krw: return "韓元"
        }
    }

    /// 切換鈕上的短名，例：「台幣」「韓幣」。
    var shortName: String {
        switch self {
        case .twd: return "台幣"
        case .krw: return "韓幣"
        }
    }

    /// 換算結果保留的小數位數（兩者都是整數單位）。
    var fractionDigits: Int { 0 }

    /// 使用者輸入時允許的小數位數。台幣維持舊行為（最多兩位），韓元沒有小數。
    var maxInputFractionDigits: Int {
        switch self {
        case .twd: return 2
        case .krw: return 0
        }
    }
}
