import SwiftUI
import UIKit

/// 記帳面板的金額卡：標籤＋幣別切換＋大數字＋換算資訊＋匯率列。
/// 手動新增、語音確認、編輯舊帳、一句話多筆的卡片內編輯共用同一個元件，行為一致。
/// 換算與存檔判斷全部在 `CurrencyAmountInput`，這裡只負責畫與轉送事件。
struct CurrencyAmountCard: View {
    @Binding var input: CurrencyAmountInput
    let isIncome: Bool
    var focus: FocusState<Bool>.Binding

    @Environment(ExchangeRateStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    /// 使用者主動重抓匯率中（點「韓元」或「重試／重新取得」）。
    @State private var isRetrying = false
    /// 使用者點過韓元但抓不到：才顯示錯誤列，不主動打擾只記台幣的人（規格 §3.6）。
    @State private var showsRateFailure = false
    /// 「重新取得」失敗：匯率列補「（更新失敗）」。
    @State private var refreshFailed = false
    /// 相對日期（今天／昨天）用；回前景時重算。
    @State private var now = Date()
    /// TextField 專用的文字鏡像。直接用「get／set 轉換過的 Binding」時，
    /// TextField 不會把轉換後的字（例如補上千分位）寫回畫面，所以改用本地 State＋onChange。
    @State private var fieldText: String

    init(input: Binding<CurrencyAmountInput>, isIncome: Bool, focus: FocusState<Bool>.Binding) {
        _input = input
        self.isIncome = isIncome
        self.focus = focus
        _fieldText = State(initialValue: input.wrappedValue.displayText)
    }

    private enum Metric {
        static let labelToAmount: CGFloat = 10
        static let amountToSecondary: CGFloat = 4
        static let secondaryToRates: CGFloat = 12
        static let retryIcon: CGFloat = 12
        static let enterOffset: CGFloat = 4
        static let enterDuration = 0.2
        static let exitDuration = 0.12
        static let revealBlur: CGFloat = 2
        static let revealFromOpacity = 0.3
        static let revealDuration = 0.18
        static let reduceMotionFade = 0.12
        static let caretRoom: CGFloat = 4
    }

    private enum LayoutState: Equatable { case plain, info, failure }

    /// 目前參與的外幣（顯示或基準任一為外幣）。
    private var activeForeign: Currency? {
        [input.displayCurrency, input.baseCurrency].first { $0 != .home }
    }

    private var isDerived: Bool {
        input.displayCurrency != input.baseCurrency && !input.displayText.isEmpty
    }

    private var layoutState: LayoutState {
        if activeForeign != nil { return .info }
        if showsRateFailure, !input.canDisplay(.krw) { return .failure }
        return .plain
    }

    // MARK: - body

    var body: some View {
        VStack(spacing: 0) {
            header
            amountRow
                .padding(.top, Metric.labelToAmount)

            switch layoutState {
            case .plain:
                EmptyView()
            case .info:
                if let currency = activeForeign {
                    infoRows(currency)
                        .transition(rowsTransition)
                }
            case .failure:
                failureRows
                    .transition(rowsTransition)
            }
        }
        .frame(maxWidth: .infinity)
        .mmCard(padding: 22)
        .animation(reduceMotion ? nil : MM.softPop, value: layoutState)
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { now = Date() }
        }
    }

    private var rowsTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: AnyTransition.opacity
                .combined(with: .offset(y: Metric.enterOffset))
                .animation(.easeOut(duration: Metric.enterDuration)),
            removal: AnyTransition.opacity
                .animation(.easeOut(duration: Metric.exitDuration))
        )
    }

    // MARK: - 列 1：標籤＋切換

    private var headerLabel: some View {
        Text(isIncome ? "收入金額" : "花了多少")
            .font(MM.font(12, .medium, relativeTo: .caption))
            .tracking(1.2) // +10%
            .foregroundStyle(MM.textTertiary)
    }

    @ViewBuilder
    private var header: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) {
                headerLabel
                currencySwitch(fillsWidth: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .center, spacing: 8) {
                headerLabel
                Spacer(minLength: 0)
                currencySwitch(fillsWidth: false)
            }
        }
    }

    private func currencySwitch(fillsWidth: Bool) -> some View {
        CurrencySwitch(
            selection: input.displayCurrency,
            state: segmentState,
            onSelect: select,
            fillsWidth: fillsWidth
        )
    }

    private func segmentState(_ currency: Currency) -> CurrencySwitch.SegmentState {
        if input.canDisplay(currency) { return .available }
        return (isRetrying || store.isLoading) ? .loading : .unavailable
    }

    // MARK: - 列 2：金額

    private var symbolColor: Color {
        input.displayCurrency == .home ? MM.textSecondary : MM.brandText
    }

    private var amountRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if isDerived {
                // 「這不是你打的，是算的」。
                Text("≈")
                    .font(MM.font(20, .bold, relativeTo: .title3))
                    .foregroundStyle(MM.textTertiary)
                    .accessibilityHidden(true)
            }
            Text(input.displayCurrency == .home ? "$" : input.displayCurrency.symbol)
                .font(MM.font(26, .bold, relativeTo: .title2))
                .foregroundStyle(symbolColor)
                .accessibilityHidden(true)
            // `.fixedSize(horizontal: true)` 曾讓金額一長就把整張 sheet 撐寬（BUG-4）。
            // 這裡改用看不見的 Text 當寬度基準、TextField 蓋在上面：符號與數字貼在一起置中，
            // 寬度仍服從父層（minimumScaleFactor 縮字），並在 `sanitized` 限制輸入長度。
            Text(input.displayText.isEmpty ? "0" : input.displayText)
                .font(MM.font(44, .heavy, relativeTo: .largeTitle))
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .padding(.trailing, Metric.caretRoom)
                .opacity(0)
                .accessibilityHidden(true)
                .overlay { amountField }
        }
        .frame(maxWidth: .infinity)
    }

    private var amountField: some View {
        TextField("0", text: $fieldText)
                .font(MM.font(44, .heavy, relativeTo: .largeTitle))
                .foregroundStyle(isIncome ? MM.income : MM.textPrimary)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.center)
                .lineLimit(1)
                .minimumScaleFactor(0.4)
                .focused(focus)
                .onChange(of: fieldText) { _, raw in
                    let clean = CurrencyDisplayFormat.sanitized(raw, for: input.displayCurrency)
                    if clean != raw { fieldText = clean }
                    input.userEdited(clean)
                }
                .onChange(of: input.displayText) { _, shown in
                    if shown != fieldText { fieldText = shown }
                }
                .accessibilityLabel(amountAccessibilityLabel)
                .accessibilityValue(amountAccessibilityValue)
                // 換幣別時數字從輕微模糊淡入（不做逐位滾動：8,000 變 195 位數落差大）。
                // 用 keyframe 而不是換 id，才不會重建 TextField 而收掉鍵盤。
                .keyframeAnimator(initialValue: Reveal(), trigger: input.displayCurrency) { content, value in
                    content.blur(radius: value.blur).opacity(value.opacity)
                } keyframes: { _ in
                    KeyframeTrack(\.blur) {
                        MoveKeyframe(reduceMotion ? 0 : Metric.revealBlur)
                        CubicKeyframe(0, duration: reduceMotion ? Metric.reduceMotionFade : Metric.revealDuration)
                    }
                    KeyframeTrack(\.opacity) {
                        MoveKeyframe(Metric.revealFromOpacity)
                        CubicKeyframe(1, duration: reduceMotion ? Metric.reduceMotionFade : Metric.revealDuration)
                    }
                }
    }

    private struct Reveal {
        var blur: Double = 0
        var opacity: Double = 1
    }

    private var amountAccessibilityLabel: String {
        "金額，\(input.displayCurrency.chineseName)"
    }

    private var amountAccessibilityValue: String {
        guard isDerived, let base = baseValueText else { return input.displayText }
        return "約 \(input.displayText) \(input.displayCurrency.chineseName)，原額 \(base) \(input.baseCurrency.chineseName)"
    }

    private var baseValueText: String? {
        CurrencyAmountInput.parse(input.baseText, currency: input.baseCurrency)
            .map { Money.string($0, in: input.baseCurrency) }
    }

    // MARK: - 列 3、4：換算資訊＋匯率

    private func infoRows(_ currency: Currency) -> some View {
        VStack(spacing: 0) {
            secondaryLine
                .padding(.top, Metric.amountToSecondary)
            if let rate = input.rates[currency] {
                rateRows(currency, rate: rate)
                    .padding(.top, Metric.secondaryToRates)
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var secondaryLine: some View {
        if case .failure(.tooSmall) = input.savedAmount() {
            Text("換算後不到 NT$ 1，無法記帳")
                .font(MM.font(15, .medium, relativeTo: .subheadline))
                .foregroundStyle(MM.warning)
                .multilineTextAlignment(.center)
        } else if let parts = secondaryParts {
            Text(styled(prefix: parts.prefix, amount: parts.amount, suffix: parts.suffix))
                .multilineTextAlignment(.center)
                .accessibilityLabel(parts.spoken)
        }
    }

    /// 次要資訊：永遠擺「會以台幣入帳的數字」或原額（規格 §1.4）。
    private var secondaryParts: (prefix: String, amount: String, suffix: String, spoken: String)? {
        guard let baseText = baseValueText else { return nil }
        let display = input.displayCurrency
        let base = input.baseCurrency
        switch (display == .home, base == .home) {
        case (true, true):
            return nil
        case (false, false):
            guard let twd = input.convertedValue(in: .home) else { return nil }
            let amount = Money.string(twd, in: .home)
            return ("約 NT$", amount, " · 以台幣入帳", "約 \(amount) 新台幣，以台幣入帳")
        case (true, false):
            return ("原額 \(base.symbol)", baseText, "", "原額 \(baseText) \(base.chineseName)")
        case (false, true):
            return ("原額 NT$", baseText, "", "原額 \(baseText) 新台幣")
        }
    }

    private func styled(prefix: String, amount: String, suffix: String) -> AttributedString {
        var lead = AttributedString(prefix + " ")
        lead.font = MM.font(15, .medium, relativeTo: .subheadline)
        lead.foregroundColor = MM.textSecondary
        var number = AttributedString(amount)
        number.font = MM.font(15, .semibold, relativeTo: .subheadline)
        number.foregroundColor = MM.textPrimary
        var tail = AttributedString(suffix)
        tail.font = MM.font(15, .medium, relativeTo: .subheadline)
        tail.foregroundColor = MM.textSecondary
        return lead + number + tail
    }

    private func rateRows(_ currency: Currency, rate: ExchangeRate) -> some View {
        let pinned = input.isRatePinned
        let age: String? = pinned ? "記帳當時的匯率" : rate.asOf.flatMap { CurrencyDisplayFormat.updatedText(asOf: $0, now: now) }
        let isStale = !pinned && (rate.asOf.map { CurrencyDisplayFormat.isStale(asOf: $0, now: now) } ?? false)
        let rateText = "\(currency.symbol)1 = NT$ \(CurrencyDisplayFormat.rateString(rate.twdPerUnit))"

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text(rateLine(rateText, age: age, isStale: isStale))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(rateSpoken(currency, rate: rate, age: age, isStale: isStale))
                Spacer(minLength: 0)
                if isStale { refreshButton }
            }
            RateAttributionLink()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rateSpoken(_ currency: Currency, rate: ExchangeRate, age: String?, isStale: Bool) -> String {
        var spoken = "匯率，1 \(currency.chineseName)等於 \(CurrencyDisplayFormat.rateString(rate.twdPerUnit)) 新台幣"
        if let age { spoken += "，\(age)" }
        if isStale { spoken += "，匯率可能已過時" }
        if refreshFailed { spoken += "，更新失敗" }
        return spoken
    }

    private func rateLine(_ rateText: String, age: String?, isStale: Bool) -> AttributedString {
        var line = AttributedString(rateText)
        line.font = MM.font(12, .regular, relativeTo: .caption)
        line.foregroundColor = MM.textSecondary
        if let age {
            var tail = AttributedString(" · \(age)")
            tail.font = MM.font(12, .regular, relativeTo: .caption)
            tail.foregroundColor = isStale ? MM.warning : MM.textSecondary
            line += tail
        }
        if refreshFailed {
            var failed = AttributedString("（更新失敗）")
            failed.font = MM.font(12, .regular, relativeTo: .caption)
            failed.foregroundColor = MM.warning
            line += failed
        }
        return line
    }

    // MARK: - 重試／重新取得

    private var refreshButton: some View {
        retryButton(title: "重新取得", spoken: "重新取得匯率", action: refreshStaleRate)
    }

    private func retryButton(title: String, spoken: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if isRetrying {
                if reduceMotion {
                    Text("重試中…")
                        .font(MM.font(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(MM.textSecondary)
                } else {
                    ProgressView().controlSize(.mini)
                }
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: Metric.retryIcon, weight: .semibold))
                    Text(title)
                        .font(MM.font(12, .semibold, relativeTo: .caption))
                }
                .foregroundStyle(MM.brandText)
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .disabled(isRetrying)
        .accessibilityLabel(spoken)
    }

    private var failureRows: some View {
        let offline = store.lastError == .network
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                Text(offline ? "沒有網路，連線後就能用韓元記帳" : "匯率服務暫時沒有回應")
                    .font(MM.font(12, .regular, relativeTo: .caption))
                    .foregroundStyle(MM.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                retryButton(title: "重試", spoken: "重試取得匯率", action: retryFromFailure)
            }
            RateAttributionLink()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, Metric.secondaryToRates)
    }

    // MARK: - 動作

    private func select(_ currency: Currency) {
        guard currency != input.displayCurrency else { return }
        UISelectionFeedbackGenerator().selectionChanged()

        // 外幣尚未參與時，第一次切過去取當下最新快取；參與後匯率就鎖定（規格 §3.5）。
        if currency != .home, activeForeign == nil {
            input.updateRates(store.availableRates)
        }
        if input.setDisplayCurrency(currency) {
            showsRateFailure = false
            announceSwitch()
            return
        }
        retryRates(thenSwitchTo: currency)
    }

    private func announceSwitch() {
        var message = "已切換為\(input.displayCurrency.chineseName)"
        if !input.displayText.isEmpty {
            message += "，\(input.displayText) \(input.displayCurrency.chineseName)"
            if input.displayCurrency != .home, let twd = input.convertedValue(in: .home) {
                message += "，約 \(Money.string(twd, in: .home)) 新台幣"
            }
        }
        UIAccessibility.post(notification: .announcement, argument: message)
    }

    /// 沒匯率時點外幣段：重抓，成功就直接切過去，失敗才顯示錯誤列。
    private func retryRates(thenSwitchTo currency: Currency) {
        guard !isRetrying else { return }
        isRetrying = true
        showsRateFailure = false
        Task {
            await store.retry()
            input.updateRates(store.availableRates)
            isRetrying = false
            if input.setDisplayCurrency(currency) {
                announceSwitch()
            } else {
                UINotificationFeedbackGenerator().notificationOccurred(.error)
                showsRateFailure = true
            }
        }
    }

    private func retryFromFailure() {
        retryRates(thenSwitchTo: .krw)
    }

    /// 匯率過舊時使用者主動「重新取得」：成功就依新匯率重算（與凍結不衝突，是使用者要求的）。
    private func refreshStaleRate() {
        guard !isRetrying else { return }
        isRetrying = true
        refreshFailed = false
        Task {
            await store.retry()
            input.updateRates(store.availableRates)
            isRetrying = false
            if store.lastError != nil {
                refreshFailed = true
                UINotificationFeedbackGenerator().notificationOccurred(.error)
            }
        }
    }
}
