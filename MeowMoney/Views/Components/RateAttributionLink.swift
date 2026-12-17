import SwiftUI

/// 匯率來源標示。ExchangeRate-API 服務條款硬性要求：用到匯率的畫面必須出現，且連到來源網站。
/// 由單一旗標 `isEnabled` 控制：false 時整段（連結與其上方間距）在記帳面板與明細頁都不渲染。
struct RateAttributionLink: View {
    /// 單一旗標。2026-12-18 使用者決定移除來源標示（匯率來源將換成不需標示者），所以先關閉。
    /// 若又換回要求標示的來源，改回 true 即可，不需動其他檔案。
    static let isEnabled = false

    private static let url = URL(string: "https://www.exchangerate-api.com")! // 常數字面值，必為合法 URL

    private enum Metric {
        /// 與上一行的間距屬於這個元件，旗標關掉時間距一起消失。
        static let topSpacing: CGFloat = 2
        /// 視覺是一行 12pt 小字；觸控區往上下撐到 ≥44，版面高度不增加。
        /// 下方多撐是因為所在卡片底部本來就有 22pt 內距，不會壓到別的可點元件。
        static let hitInsetTop: CGFloat = 7
        static let hitInsetBottom: CGFloat = 22
    }

    var body: some View {
        if Self.isEnabled {
            Link(destination: Self.url) {
                Text("Rates By Exchange Rate API")
                    .font(MM.font(12, .regular, relativeTo: .caption))
                    .underline()
                    .foregroundStyle(MM.textSecondary)
                    .padding(.top, Metric.hitInsetTop)
                    .padding(.bottom, Metric.hitInsetBottom)
                    .contentShape(Rectangle())
                    .padding(.top, -Metric.hitInsetTop)
                    .padding(.bottom, -Metric.hitInsetBottom)
            }
            .padding(.top, Metric.topSpacing)
            .accessibilityLabel("Rates By Exchange Rate API")
            .accessibilityHint("開啟匯率服務網站")
            .accessibilityAddTraits(.isLink)
        }
    }
}
