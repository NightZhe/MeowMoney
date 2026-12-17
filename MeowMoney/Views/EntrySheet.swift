import SwiftUI
import SwiftData
import UIKit
import Speech
import AVFoundation

/// 可編輯的一筆帳（尚未寫入資料庫）。
struct EntryDraft {
    /// 雙幣別金額欄狀態（基準幣別、顯示幣別、匯率）。存檔一律走 `savedAmount()`。
    var amountInput: CurrencyAmountInput
    var category: ExpenseCategory = .food
    var note: String = ""
    var date: Date = Date()
    var isIncome: Bool = false
    var transcript: String = ""

    /// 能存檔時的台幣金額；沒填、無效、換算後不到 NT$ 1 都是 nil。
    var twdAmount: Decimal? {
        if case .success(let saved) = amountInput.savedAmount() { return saved.twdAmount }
        return nil
    }

    /// 顯示或基準任一為外幣：這張表單的匯率就凍結，背景更新不在使用者眼前改數字（規格 §3.5）。
    var involvesForeignCurrency: Bool {
        amountInput.displayCurrency != .home || amountInput.baseCurrency != .home
    }

    init(rates: [Currency: ExchangeRate] = [:]) {
        amountInput = CurrencyAmountInput(rates: rates)
    }

    /// 語音／打字辨識出的金額一律當台幣（不改 `ExpenseParser`）。
    init(parsed: ParsedEntry, rates: [Currency: ExchangeRate] = [:]) {
        amountInput = CurrencyAmountInput(twdAmount: parsed.amount, rates: rates)
        category = parsed.category
        note = parsed.note
        date = parsed.date
        isIncome = parsed.isIncome
        transcript = parsed.transcript
    }

    /// 「手動修正」用既有值初始化，不是 parse 結果（階段2-3規格 §1.4）。
    init(expense: Expense, currentRates: [Currency: ExchangeRate] = [:]) {
        amountInput = CurrencyAmountInput(expense: expense, currentRates: currentRates)
        category = expense.category
        note = expense.note
        date = expense.date
        isIncome = expense.isIncome
        transcript = expense.transcript
    }
}

/// 語音／手動新增一筆帳。語音辨識完成後會停在確認畫面，讓使用者改完再存。
struct EntrySheet: View {
    /// `.edit`：「手動修正」（01）與「一句話記多筆」卡片內編輯（07，本階段不做）共用同一個
    /// 表單機制——跳過聆聽，直接用既有 `Expense` 的值進editing，存檔時寫回而不新建
    /// （階段2-3規格 §1.4／§5 第 4 項）。
    enum Mode { case voice, manual, edit(Expense) }
    private enum Stage { case listening, editing, saved }

    let mode: Mode

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(ExchangeRateStore.self) private var rateStore

    @State private var recognizer = SpeechRecognizer()
    @State private var stage: Stage = .listening
    @State private var draft = EntryDraft()
    @State private var typedText: String = ""
    @State private var detent: PresentationDetent = .medium
    @State private var showDatePicker = false
    @State private var amountFocused = false
    /// ③ 完全聽不懂：解析不出金額時，在 editingView 頂部提示「用鍵盤補上」。
    /// 只在語音／打字辨識結果本身沒有金額時觸發（`.manual`／`.edit` 都不該顯示這個）；
    /// 一旦使用者開始輸入金額（哪怕金額還無效）就收掉，不用等到金額有效才消失
    /// （階段2-3規格 §2.3）。
    @State private var showAmountHint = false
    /// ④ 環境太吵／靜音太久 vs 「App 被切到背景暫停」：Service 層已經分開成
    /// `.timeout`（沒聽到內容）與 `.idle`（`cancel()` 造成，含背景中斷）兩種 state，
    /// 但背景中斷本身在 Service 層仍然只是 `.idle`，沒有專屬 case——這裡保留一個
    /// View 層才知道的旗標來分岔文案（規格 §2.4）。
    /// **重置點**：每次真的重新開始聆聽（`setUp()` 的 `.voice` 分支、
    /// `restartListening()`）都會歸零，因為那才是「上一次背景中斷」這個資訊
    /// 失效的時間點；只在 `scenePhase` 切到 `.background` 時設為 true。
    /// 舊版 bug：只有賦值成 true，全檔沒有任何一處歸零，導致背景中斷發生過一次後，
    /// 之後每一次「沒聽到聲音」（`.timeout`）都會被誤判成「已暫停」。
    @State private var wasInterruptedByBackground = false

    // MARK: - 07 一句話多筆

    /// 非 nil＝確認卡清單模式；nil＝現有單筆表單（階段2-3規格 §3.3）。
    @State private var multiDrafts: [EntryDraft]? = nil
    /// 使用者送出的整句原話，給確認卡上方的引用 chip 用（跟切出來的片段 transcript 不同）。
    @State private var multiEntryRawText: String = ""
    /// 非 nil＝正在編輯 `multiDrafts[index]`，重用單筆表單，`stage` 本身不變。
    @State private var editingCardIndex: Int? = nil
    /// 批次存檔完成後，`savedView` 要顯示「共 N 筆」；nil 代表這次是單筆存檔。
    @State private var savedMultiCount: Int? = nil

    var body: some View {
        ZStack {
            MM.bgBase.ignoresSafeArea()

            switch stage {
            case .listening: listeningView
            case .editing: editingView
            case .saved: savedView
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MM.R.xl)
        .onAppear(perform: setUp)
        .onDisappear { recognizer.cancel() }
        .task { await rateStore.refreshIfNeeded() }
        // 匯率後到：只餵給還沒用到外幣的表單；用到外幣的凍結不動（`syncRates`）。
        .onChange(of: rateStore.availableRates) { _, rates in syncRates(rates) }
        .onChange(of: scenePhase) { _, newPhase in
            // 聆聽中被切到背景（切別的 App／接電話）：不能假裝還在錄音，先取消收工，
            // 回前景後畫面停在 .listening 但顯示「已暫停」文案（見 promptText）。
            guard newPhase == .background, stage == .listening, recognizer.state.isListening else { return }
            wasInterruptedByBackground = true
            recognizer.cancel()
        }
    }

    // MARK: - 啟動

    private func setUp() {
        switch mode {
        case .manual:
            draft = EntryDraft(rates: rateStore.availableRates)
            stage = .editing
            detent = .large
        case .edit(let expense):
            draft = EntryDraft(expense: expense, currentRates: rateStore.availableRates)
            stage = .editing
            detent = .large
        case .voice:
            draft = EntryDraft(rates: rateStore.availableRates)
            stage = .listening
            detent = .medium
            wasInterruptedByBackground = false
            recognizer.onFinish = { text in
                accept(text: text)
            }
            Task { await recognizer.start() }
        }
    }

    /// 07：改叫 `parseMultiple`，依片數分三支（階段2-3規格 §3.1）。
    private func accept(text: String) {
        let results = ExpenseParser.parseMultiple(text)
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()

        switch results.count {
        case 0:
            // 完全解析不出東西：沿用③的呈現，空殼 draft 走進現有單筆表單，不新增畫面
            // （規格 §3.1 分支 1）。
            var empty = EntryDraft(rates: rateStore.availableRates)
            empty.category = .other
            empty.transcript = text
            draft = empty
            multiDrafts = nil
            showAmountHint = true
            withAnimation(MM.bouncy) {
                stage = .editing
                detent = .large
            }
            amountFocused = true

        case 1:
            // 只解析出一筆：退回單筆流程，跟今天的體驗完全一樣（附錄定案，規格 §3.2 選 A）。
            let parsed = results[0]
            draft = EntryDraft(parsed: parsed, rates: rateStore.availableRates)
            multiDrafts = nil
            showAmountHint = parsed.amount == nil
            withAnimation(MM.bouncy) {
                stage = .editing
                detent = .large
            }
            if showAmountHint {
                amountFocused = true
            }

        default:
            // 07：一句話多筆，新增確認卡清單（規格 §3.3）。
            multiEntryRawText = text
            multiDrafts = results.map { EntryDraft(parsed: $0, rates: rateStore.availableRates) }
            editingCardIndex = nil
            showAmountHint = false
            withAnimation(MM.bouncy) {
                stage = .editing
                detent = .large
            }
        }
    }

    /// 新匯率只餵給還沒用到外幣的草稿；用到外幣的（含釘住舊匯率的編輯）維持原匯率。
    private func syncRates(_ rates: [Currency: ExchangeRate]) {
        if !draft.involvesForeignCurrency {
            draft.amountInput.updateRates(rates)
        }
        guard var drafts = multiDrafts else { return }
        for index in drafts.indices where !drafts[index].involvesForeignCurrency {
            drafts[index].amountInput.updateRates(rates)
        }
        multiDrafts = drafts
    }

    // MARK: - 權限

    /// 系統已經不會再跳權限視窗（使用者拒絕過，且不是「尚未詢問」狀態）。
    /// 只讀系統權限狀態，不做任何解析/計算——不是商業邏輯，等同讀
    /// `\.accessibilityReduceMotion` 這類環境值。
    private var isPermissionPermanentlyDenied: Bool {
        SFSpeechRecognizer.authorizationStatus() == .denied
            || AVAudioApplication.shared.recordPermission == .denied
    }

    // MARK: - 聆聽中

    private var listeningView: some View {
        // 用 ScrollView 包住：Dynamic Type 拉到最大時，貓臉＋提示文字＋按鈕＋打字輸入
        // 疊在一起會超過 .medium detent 的高度，沒有 ScrollView 會被硬擠壓到文字被截斷。
        ScrollView {
            listeningContent
                .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
    }

    private var listeningContent: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)

            CatFaceView(
                mood: recognizer.state.isListening ? .listening : .confused,
                size: 110,
                level: recognizer.level
            )

            SoundWaveView(level: recognizer.level, isActive: recognizer.state.isListening)

            Text(promptText)
                .font(MM.font(19, .semibold, relativeTo: .title3))
                .foregroundStyle(recognizer.transcript.isEmpty ? MM.textSecondary : MM.textPrimary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 28)
                .frame(minHeight: 56)
                .animation(.easeOut(duration: 0.15), value: recognizer.transcript)

            if case .denied(let message) = recognizer.state {
                Text(isPermissionPermanentlyDenied ? "請至設定 App 開啟麥克風權限" : message)
                    .font(MM.font(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(MM.warning)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)

                if isPermissionPermanentlyDenied {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Text("前往設定")
                            .font(MM.font(15, .bold, relativeTo: .subheadline))
                            .foregroundStyle(MM.textOnBrand)
                            .padding(.horizontal, 22)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(MM.brandStrong))
                    }
                    .squishy()
                    .accessibilityLabel("前往設定")
                    .accessibilityHint("到系統設定開啟喵嗚記帳的麥克風與語音辨識權限")
                }
            }
            if case .failed(let message) = recognizer.state {
                Text(message)
                    .font(MM.font(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(MM.warning)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 30)
            }

            HStack(spacing: 14) {
                Button {
                    recognizer.cancel()
                    dismiss()
                } label: {
                    Text("取消")
                        .font(MM.font(16, .semibold, relativeTo: .callout))
                        .foregroundStyle(MM.textSecondary)
                        .padding(.horizontal, 20)
                        .frame(minWidth: 92, minHeight: 50)
                        .background(Capsule().fill(MM.surfaceCard))
                }
                .squishy()

                Button {
                    if recognizer.state.isListening {
                        recognizer.stop()
                    } else {
                        // `.idle`／`.timeout`／`.denied`／`.failed` 都停在這個畫面，
                        // 文字已經是「重新聆聽」，動作要跟著真的重新開始聆聽，
                        // 不能繼續呼叫 `stop()`（會被 guard 擋掉，變成死按鈕）。
                        // `.failed` 的成因（辨識器暫時不可用／音訊啟動失敗）跟權限
                        // 被拒無關，重試合理；權限被拒是另一個獨立的 `.denied` 分支，
                        // 已經有專屬的「前往設定」按鈕處理那條路。
                        restartListening()
                    }
                } label: {
                    Text(recognizer.state.isListening ? "說完了" : "重新聆聽")
                        .font(MM.font(17, .bold, relativeTo: .headline))
                        // 原本用白字配淺蜜桃只有 1.99:1，跟 mic 按鈕同一個 bug，一併修正。
                        .foregroundStyle(MM.textOnBrand)
                        .padding(.horizontal, 20)
                        .frame(minWidth: 150, minHeight: 50)
                        .background(Capsule().fill(MM.brandStrong))
                }
                .squishy()
                .disabled(recognizer.state == .preparing)
            }

            typingFallback

            Spacer(minLength: 8)
        }
        .padding(.vertical, 12)
    }

    private var promptText: String {
        if !recognizer.transcript.isEmpty { return recognizer.transcript }
        switch recognizer.state {
        case .preparing: return "準備中…"
        case .listening: return "說說看：「午餐便當一百二」"
        case .denied: return "沒有權限，可以先用打字的"
        case .failed: return "聽不到聲音，可以先用打字的"
        case .timeout: return "沒聽到聲音，可以再說一次"
        case .idle:
            // 「沒聽到內容」已經獨立成 `.timeout`，這裡的 `.idle` 只會是 `cancel()`
            // 造成的（背景中斷／使用者取消／切到打字）；停留在 .listening 畫面上
            // 還看得到 `.idle` 的情況目前只剩背景中斷這一種，用旗標分岔文案
            // （見 `wasInterruptedByBackground` 註記）。旗標為 false 時退回逾時文案，
            // 是防禦性預設，不是預期會走到的分支。
            return wasInterruptedByBackground
                ? "已暫停，點「重新聆聽」繼續"
                : "沒聽到聲音，可以再說一次"
        }
    }

    private var typingFallback: some View {
        HStack(spacing: 10) {
            TextField("或直接打字，例如：計程車 250", text: $typedText)
                .font(MM.font(16, .medium, relativeTo: .body))
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                // 標準字級下含 padding 只有 43pt，差一點點就不足 44——
                // 一併修掉（驗收退回 BUG-1 要求整個 App 掃過一輪）。
                .frame(minHeight: 44)
                .background(Capsule().fill(MM.surfaceCard))
                .submitLabel(.done)
                .onSubmit(submitTypedText)

            Button(action: submitTypedText) {
                Image(systemName: "arrow.right")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(MM.textOnBrand)
                    .frame(width: 44, height: 44)
                    .background(Circle().fill(typedText.isEmpty ? MM.textSecondary : MM.brandStrong))
            }
            .squishy()
            .disabled(typedText.isEmpty)
            .accessibilityLabel("送出打字內容")
        }
        .padding(.horizontal, 24)
    }

    private func submitTypedText() {
        let text = typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        recognizer.cancel()
        typedText = ""
        accept(text: text)
    }

    // MARK: - 確認與編輯

    /// 三種內容互斥切換，`stage` 本身維持 `.editing`，不新增 `Stage` case
    /// （規格 §3.3）：確認卡清單／卡片內編輯（重用單筆表單）／一般單筆表單。
    private var editingView: some View {
        Group {
            if let drafts = multiDrafts, editingCardIndex == nil {
                multiEntryConfirmView(drafts)
            } else {
                singleEntryForm
            }
        }
        .sheet(isPresented: $showDatePicker) {
            datePickerSheet
        }
    }

    private var singleEntryForm: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    if !draft.transcript.isEmpty {
                        HStack(spacing: 8) {
                            Image(systemName: "quote.opening")
                                .font(.system(size: 11))
                            Text(draft.transcript)
                                .font(MM.font(13, .medium, relativeTo: .footnote))
                                .lineLimit(2)
                        }
                        .foregroundStyle(MM.textSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(MM.surfaceCard.opacity(0.8)))
                    }

                    if showAmountHint {
                        Text("沒聽清楚金額，用鍵盤補上就好")
                            .font(MM.font(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(MM.warning)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel("沒聽清楚金額，用鍵盤補上就好")
                    }

                    typeToggle
                    CurrencyAmountCard(input: $draft.amountInput, isIncome: draft.isIncome, focus: $amountFocused)
                    categoryPicker

                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(text: "備註")
                        TextField("例如：跟同事吃飯", text: $draft.note)
                            .font(MM.font(16, .medium, relativeTo: .body))
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: MM.R.md, style: .continuous).fill(MM.surfaceCard))
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(text: "日期")
                        dateField
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 18)
                .padding(.bottom, 24)
            }
            .scrollDismissesKeyboard(.interactively)

            entrySaveBar
        }
        // 一旦開始輸入就收掉提示，不用等到金額有效才消失（規格 §2.3）。
        .onChange(of: draft.amountInput.baseText) { _, text in
            if showAmountHint, !text.isEmpty { showAmountHint = false }
        }
    }

    // MARK: - 07 一句話多筆：確認卡清單

    private func multiEntryConfirmView(_ drafts: [EntryDraft]) -> some View {
        VStack(spacing: 0) {
            ScrollView {
                if drafts.isEmpty {
                    multiEntryEmptyState
                        .padding(.top, 40)
                } else {
                    VStack(spacing: 20) {
                        SectionHeader(text: "確認這 \(drafts.count) 筆")

                        if !multiEntryRawText.isEmpty {
                            HStack(spacing: 8) {
                                Image(systemName: "quote.opening")
                                    .font(.system(size: 11))
                                Text(multiEntryRawText)
                                    .font(MM.font(13, .medium, relativeTo: .footnote))
                                    .lineLimit(2)
                            }
                            .foregroundStyle(MM.textSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Capsule().fill(MM.surfaceCard.opacity(0.8)))
                        }

                        LazyVStack(spacing: 12) {
                            ForEach(Array(drafts.enumerated()), id: \.offset) { index, entryDraft in
                                multiEntryCard(entryDraft, index: index)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 18)
                    .padding(.bottom, 24)
                }
            }
            .scrollDismissesKeyboard(.interactively)

            if !drafts.isEmpty {
                multiSaveBar(drafts)
            }
        }
    }

    private func multiEntryCard(_ entryDraft: EntryDraft, index: Int) -> some View {
        let hasAmount = entryDraft.twdAmount != nil
        return HStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: MM.R.chip, style: .continuous)
                        .fill(entryDraft.category.color.opacity(0.14))
                        .frame(width: 46, height: 46)
                    Text(entryDraft.category.emoji)
                        .font(.system(size: 22))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(entryDraft.category.title)
                        .font(MM.font(16, .semibold, relativeTo: .callout))
                        .foregroundStyle(MM.textPrimary)
                        .lineLimit(1)
                    if !entryDraft.note.isEmpty {
                        Text(entryDraft.note)
                            .font(MM.font(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(MM.textTertiary)
                            .lineLimit(1)
                    }
                }
                .frame(minWidth: 60, alignment: .leading)

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    if let amount = entryDraft.twdAmount {
                        Text(Money.signed(amount, isIncome: entryDraft.isIncome))
                            .font(MM.font(22, .bold, relativeTo: .body))
                            .monospacedDigit()
                            .foregroundStyle(entryDraft.isIncome ? MM.income : MM.expense)
                        // 韓元來源的卡片多一行原額，一次存多筆前最後對帳用（規格 §5）。
                        if let original = originalLabel(entryDraft) {
                            Text(original)
                                .font(MM.font(12, .medium, relativeTo: .caption))
                                .monospacedDigit()
                                .foregroundStyle(MM.textSecondary)
                        }
                    } else {
                        Text("未填金額")
                            .font(MM.font(13, .medium, relativeTo: .footnote))
                            .foregroundStyle(MM.warning)
                    }
                }
                .lineLimit(1)
                .minimumScaleFactor(0.4)
            }
            .contentShape(Rectangle())
            .onTapGesture { beginEditingCard(index) }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel("\(entryDraft.category.title)，\(amountAccessibilityLabel(entryDraft))")
            .accessibilityHint("點兩下編輯這筆")

            deleteButton(index: index, entryDraft: entryDraft)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .mmRow(padding: 0, cornerRadius: MM.R.md)
        .overlay {
            if !hasAmount {
                RoundedRectangle(cornerRadius: MM.R.md, style: .continuous)
                    .stroke(MM.warning, lineWidth: 1.5)
            }
        }
    }

    /// 視覺 20pt 的 `xmark.circle.fill`，觸控區用透明 frame 撐到 44pt（規格 §3.3／§7）。
    private func deleteButton(index: Int, entryDraft: EntryDraft) -> some View {
        Button {
            let animation: Animation? = reduceMotion ? nil : MM.bouncy
            withAnimation(animation) {
                _ = multiDrafts?.remove(at: index)
            }
        } label: {
            Image(systemName: "xmark.circle.fill")
                .font(.system(size: 20))
                .foregroundStyle(MM.textTertiary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("刪除這筆：\(entryDraft.category.title)，\(amountAccessibilityLabel(entryDraft))")
    }

    private func amountAccessibilityLabel(_ entryDraft: EntryDraft) -> String {
        guard let amount = entryDraft.twdAmount else { return "未填金額" }
        var label = Money.signed(amount, isIncome: entryDraft.isIncome) + " 元"
        if case .success(let saved) = entryDraft.amountInput.savedAmount(),
           let original = saved.originalAmount, let currency = saved.originalCurrencyCode.flatMap({ Currency(code: $0) }) {
            label += "，原額 \(Money.string(original, in: currency)) \(currency.chineseName)"
        }
        return label
    }

    /// 韓元基準的卡片才有：例 `₩8,000`。
    private func originalLabel(_ entryDraft: EntryDraft) -> String? {
        guard case .success(let saved) = entryDraft.amountInput.savedAmount(),
              let original = saved.originalAmount,
              let currency = saved.originalCurrencyCode.flatMap({ Currency(code: $0) }) else { return nil }
        return Money.symbolString(original, in: currency)
    }

    /// 全部卡片刪光：卡片清單區改顯示空狀態＋兩個動作，不留下不能動作的空白區塊
    /// （規格 §3.3「Empty」）。
    private var multiEntryEmptyState: some View {
        VStack(spacing: 20) {
            CuteEmptyState(mood: .confused, title: "都刪光了", subtitle: "要不要重新說一次？")

            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(MM.font(16, .semibold, relativeTo: .callout))
                        .foregroundStyle(MM.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Capsule().fill(MM.surfaceCard))
                }
                .squishy()

                Button(action: restartListening) {
                    Text("重新輸入")
                        .font(MM.font(16, .bold, relativeTo: .headline))
                        .foregroundStyle(MM.textOnBrand)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(Capsule().fill(MM.brandStrong))
                }
                .squishy()
            }
        }
        .padding(.horizontal, 22)
    }

    private func multiSaveBar(_ drafts: [EntryDraft]) -> some View {
        let total = drafts.reduce(Decimal(0)) { $0 + ($1.twdAmount ?? 0) }
        let disabled = drafts.isEmpty || drafts.contains { $0.twdAmount == nil }
        return HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Text("取消")
                    .font(MM.font(16, .semibold, relativeTo: .callout))
                    .foregroundStyle(MM.textSecondary)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 88, minHeight: 52)
                    .background(Capsule().fill(MM.surfaceCard))
            }
            .squishy()

            Button(action: saveAllMultiDrafts) {
                Text("全部存入帳本・共 \(drafts.count) 筆・$\(Money.string(total))")
                    .font(MM.font(16, .bold, relativeTo: .callout))
                    .multilineTextAlignment(.center)
                    // AX 級距下單行放不下整句，寧可換到 2 行也不截斷文字
                    // （驗收要求「文字不截斷」）；minHeight 52 只是下限，Capsule 隨內容長高。
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(MM.textOnBrand)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Capsule().fill(disabled ? MM.textSecondary : MM.brandStrong))
            }
            .squishy()
            .disabled(disabled)
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 14)
        .background {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private func beginEditingCard(_ index: Int) {
        guard let drafts = multiDrafts, drafts.indices.contains(index) else { return }
        draft = drafts[index]
        showAmountHint = false
        editingCardIndex = index
    }

    private func saveAllMultiDrafts() {
        guard let drafts = multiDrafts, !drafts.isEmpty,
              !drafts.contains(where: { $0.twdAmount == nil }) else { return }
        for entryDraft in drafts {
            guard case .success(let saved) = entryDraft.amountInput.savedAmount() else { continue }
            let expense = Expense(
                amount: saved.twdAmount,
                category: entryDraft.isIncome ? .income : entryDraft.category,
                note: entryDraft.note,
                date: entryDraft.date,
                isIncome: entryDraft.isIncome,
                transcript: entryDraft.transcript,
                originalAmount: saved.originalAmount,
                originalCurrencyCode: saved.originalCurrencyCode,
                exchangeRate: saved.exchangeRate
            )
            context.insert(expense)
        }
        try? context.save()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        savedMultiCount = drafts.count
        withAnimation(MM.bouncy) {
            stage = .saved
            detent = .medium
        }
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        }
    }

    /// 「重新輸入」：回語音輸入，比照 `setUp()` 的 `.voice` 分支重啟聆聽
    /// （規格 §3.3 Empty）。
    private func restartListening() {
        multiDrafts = nil
        multiEntryRawText = ""
        wasInterruptedByBackground = false
        withAnimation(MM.bouncy) {
            stage = .listening
            detent = .medium
        }
        Task { await recognizer.start() }
    }

    // 系統 compact DatePicker 本身的可點按鈕實測只有約 36pt 高，且是原生控件——
    // `.frame(minHeight:)`／`.controlSize(.large)` 都只會撐大外層版位或完全沒效果，
    // 不會撐大它真正的命中範圍（模擬器實機點擊驗證過：外層多出來的空間點下去沒反應，
    // `.controlSize(.large)` 對這顆 compact picker 也量不出尺寸變化）。改成自訂
    // Button 開全螢幕的日期時間 sheet，觸控區完全由我們自己定義，保證 ≥44pt
    // （驗收退回 BUG-1）。
    private var dateField: some View {
        Button {
            showDatePicker = true
        } label: {
            HStack(spacing: 8) {
                Text(draft.date.formatted(.dateTime.year().month().day().locale(Locale(identifier: "zh_TW"))))
                Text(draft.date.formatted(.dateTime.hour().minute().locale(Locale(identifier: "zh_TW"))))
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(MM.textTertiary)
            }
            .font(MM.font(16, .medium, relativeTo: .body))
            .foregroundStyle(MM.textPrimary)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: MM.R.md, style: .continuous).fill(MM.surfaceCard))
        }
        .squishy()
        .accessibilityLabel("日期與時間，\(draft.date.formatted(.dateTime.month().day().hour().minute()))")
        .accessibilityHint("點兩下修改日期與時間")
    }

    // `.graphical` 樣式在有 `.hourAndMinute` 時，時間列會被畫在月曆格線下方，
    // 整體高度超過 `.medium` detent、且內容不可捲動——時間永遠看不到也點不到
    // （獨立驗收實測：連續 swipe 前後截圖完全相同，時間根本無法修改）。
    // 改用 `.wheel`：日期與時間三顆滾輪一次展開、無隱藏內容、不需捲動，
    // 滾輪本身是系統控件，命中範圍遠大於 44pt，不會重蹈原生 compact picker 的
    // 觸控目標問題（那次的問題是「小按鈕」，這裡是「大滾輪」，本質不同）。
    private var datePickerSheet: some View {
        NavigationStack {
            DatePicker(
                "日期與時間",
                selection: $draft.date,
                displayedComponents: [.date, .hourAndMinute]
            )
            .datePickerStyle(.wheel)
            .labelsHidden()
            .tint(MM.brandStrong)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8)
            .navigationTitle("日期與時間")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { showDatePicker = false }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    private var typeToggle: some View {
        HStack(spacing: 0) {
            ForEach([false, true], id: \.self) { incomeOption in
                Button {
                    withAnimation(MM.softPop) {
                        draft.isIncome = incomeOption
                        draft.category = incomeOption ? .income : (draft.category == .income ? .food : draft.category)
                    }
                } label: {
                    Text(incomeOption ? "收入" : "支出")
                        .font(MM.font(16, .bold, relativeTo: .callout))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .foregroundStyle(draft.isIncome == incomeOption ? MM.textOnBrand : MM.textSecondary)
                        .background(
                            Capsule().fill(
                                draft.isIncome == incomeOption
                                ? (incomeOption ? MM.income : MM.brandStrong)
                                : Color.clear
                            )
                        )
                }
                // 視覺膠囊維持原本 vertical padding 11 的高度，觸控區用透明 frame
                // 擴到 44pt（驗收退回 BUG-1，同 CategoryChip 的做法）。
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .squishy()
                .accessibilityAddTraits(draft.isIncome == incomeOption ? [.isSelected] : [])
            }
        }
        .padding(5)
        .background(Capsule().fill(MM.surfaceCard))
    }

    private var categoryPicker: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(text: "分類")
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 92), spacing: 10)],
                alignment: .leading,
                spacing: 10
            ) {
                ForEach(draft.isIncome ? [ExpenseCategory.income] : ExpenseCategory.expenseCases) { category in
                    CategoryChip(category: category, isSelected: draft.category == category) {
                        withAnimation(MM.softPop) { draft.category = category }
                    }
                }
            }
        }
    }

    /// 一般單筆存檔／「手動修正」更新／07 卡片內編輯完成，三種情境共用同一顆存檔列，
    /// 靠 `editingCardIndex` 分岔文案與行為（規格 §3.3：卡片內編輯的「取消」不是
    /// `dismiss()`，是回卡片清單捨棄變更）。
    private var entrySaveBar: some View {
        HStack(spacing: 12) {
            Button {
                if editingCardIndex != nil {
                    editingCardIndex = nil
                } else {
                    dismiss()
                }
            } label: {
                Text("取消")
                    .font(MM.font(16, .semibold, relativeTo: .callout))
                    .foregroundStyle(MM.textSecondary)
                    .padding(.horizontal, 16)
                    .frame(minWidth: 88, minHeight: 52)
                    .background(Capsule().fill(MM.surfaceCard))
            }
            .squishy()

            Button(action: handleEntrySave) {
                Text(entrySaveTitle)
                    .font(MM.font(18, .bold, relativeTo: .title3))
                    .foregroundStyle(MM.textOnBrand)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Capsule().fill(isEntrySaveDisabled ? MM.textSecondary : MM.brandStrong))
            }
            .squishy()
            .disabled(isEntrySaveDisabled)
        }
        .padding(.horizontal, 22)
        .padding(.top, 10)
        .padding(.bottom, 14)
        // Rectangle 而非帶圓角形狀——saveBar 貼齊 sheet 左右與底部安全區，
        // 圓角由 sheet 本身的 presentationCornerRadius 負責。
        .background {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    /// 「手動修正」：`mode` 是 `.edit`。用來切 saveBar 文案，不涉及解析／計算，
    /// 純粹讀 `Mode` 這個 View 自己的列舉，不是商業邏輯。
    private var isEditingExisting: Bool {
        if case .edit = mode { return true }
        return false
    }

    private var entrySaveTitle: String {
        if editingCardIndex != nil { return "更新" }
        return isEditingExisting ? "更新" : "存進帳本"
    }

    /// 卡片內編輯（07）允許在金額未填時也能「更新」回卡片清單——那筆卡片會顯示
    /// 「未填金額」警示，整批存檔的門檻交給 `multiSaveBar` 的 `disabled` 條件把關，
    /// 不在這裡重複擋（規格 §3.3）。
    private var isEntrySaveDisabled: Bool {
        editingCardIndex == nil && draft.twdAmount == nil
    }

    private func handleEntrySave() {
        amountFocused = false
        if let index = editingCardIndex {
            multiDrafts?[index] = draft
            editingCardIndex = nil
            return
        }
        save()
    }

    private func save() {
        guard case .success(let saved) = draft.amountInput.savedAmount() else { return }
        amountFocused = false
        switch mode {
        case .voice, .manual:
            let expense = Expense(
                amount: saved.twdAmount,
                category: draft.isIncome ? .income : draft.category,
                note: draft.note,
                date: draft.date,
                isIncome: draft.isIncome,
                transcript: draft.transcript,
                originalAmount: saved.originalAmount,
                originalCurrencyCode: saved.originalCurrencyCode,
                exchangeRate: saved.exchangeRate
            )
            context.insert(expense)
        case .edit(let expense):
            // 寫回既有 Expense，不新建。`transcript` 不動——原話永遠不動，
            // 手動修正跟「重新解析」共用同一條原則（階段2-3規格 §1）。
            // 金額四個欄位整組覆寫（基準是台幣時韓元原額／代碼／匯率寫回 nil）；
            // 但數字沒被動過就沿用存下的值，不重算（規格 §3.7）。
            let untouched = CurrencyAmountInput(expense: expense).savedAmount() == .success(saved)
            if !untouched {
                expense.amount = saved.twdAmount
                expense.originalAmount = saved.originalAmount
                expense.originalCurrencyCode = saved.originalCurrencyCode
                expense.exchangeRate = saved.exchangeRate
            }
            expense.category = draft.isIncome ? .income : draft.category
            expense.note = draft.note
            expense.date = draft.date
            expense.isIncome = draft.isIncome
        }
        try? context.save()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        withAnimation(MM.bouncy) {
            stage = .saved
            detent = .medium
        }
        Task {
            try? await Task.sleep(nanoseconds: 900_000_000)
            dismiss()
        }
    }

    // MARK: - 存檔完成

    private var savedView: some View {
        VStack(spacing: 16) {
            CatFaceView(mood: .happy, size: 130)
            if let savedMultiCount {
                // 07 批次存檔：規格 §3.3「savedView 文案改『記好了！共 N 筆』」。
                Text("記好了！共 \(savedMultiCount) 筆")
                    .font(MM.font(24, .bold, relativeTo: .title2))
                    .foregroundStyle(MM.textPrimary)
            } else {
                Text("記好了！")
                    .font(MM.font(24, .bold, relativeTo: .title2))
                    .foregroundStyle(MM.textPrimary)
                Text("\(draft.isIncome ? "收入" : "支出") $\(Money.string(draft.twdAmount ?? 0))")
                    .font(MM.font(17, .semibold, relativeTo: .headline))
                    .monospacedDigit()
                    .foregroundStyle(draft.isIncome ? MM.income : MM.expense)
                if let original = originalLabel(draft) {
                    Text("原額 \(original)")
                        .font(MM.font(13, .medium, relativeTo: .footnote))
                        .monospacedDigit()
                        .foregroundStyle(MM.textSecondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    Color.gray
        .sheet(isPresented: .constant(true)) {
            EntrySheet(mode: .manual)
        }
        .environment(ExchangeRateStore())
        .modelContainer(PreviewData.container)
}
