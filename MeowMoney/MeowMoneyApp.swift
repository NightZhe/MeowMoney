import SwiftUI
import SwiftData

@main
struct MeowMoneyApp: App {
    /// 整個 app 只有一個匯率 store；記帳面板從 environment 取用。
    @State private var rateStore = ExchangeRateStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .tint(MM.brandText)
                .environment(rateStore)
                .task { await rateStore.refreshIfNeeded() }
        }
        .modelContainer(for: Expense.self)
    }
}
