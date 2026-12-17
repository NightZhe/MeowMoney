import SwiftUI

extension View {
    /// 視覺高度不變，命中範圍向上下撐開（`.frame()` 只放大版面、不會讓透明區域吃命中測試）。
    /// 先加 padding 撐出可點範圍、`contentShape` 認領它，再用負 padding 把版面高度收回去。
    func extendedHitArea(vertical: CGFloat) -> some View {
        padding(.vertical, vertical)
            .contentShape(Rectangle())
            .padding(.vertical, -vertical)
    }
}

/// 金額卡右上角的兩段式幣別切換（台幣｜韓元）。
/// 獨立成小 View：位置之後可能依對照再微調，搬動時只需要換掉放它的那一行。
/// 只負責「畫選中狀態並回報點擊」，不持有任何幣別或匯率狀態。
struct CurrencySwitch: View {
    /// 單一段的可用狀態；外幣沒匯率時由呼叫方決定是 `.loading` 還是 `.unavailable`。
    enum SegmentState: Equatable {
        case available
        /// 第一次抓匯率中：段內右側顯示轉圈、整段不可點。
        case loading
        /// 沒匯率可用：文字變淡但仍可點（點了＝重試）。
        case unavailable
    }

    let selection: Currency
    let state: (Currency) -> SegmentState
    let onSelect: (Currency) -> Void
    /// 輔助級字級下撐滿寬度、兩段等寬。
    var fillsWidth = false

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumbSpace

    private enum Metric {
        static let trackInset: CGFloat = 3
        /// 視覺高度；實際觸控高度由 `hitInset` 撐到 44。
        static let visualHeight: CGFloat = 34
        static let accessibleHeight: CGFloat = 44
        static let hitInset: CGFloat = 5
        static let segmentPadding: CGFloat = 14
        static let spinnerSize: CGFloat = 14
        static let thumbShadowAlpha = 0.07
        static let thumbShadowRadius: CGFloat = 6
        static let thumbShadowY: CGFloat = 2
        static let darkStrokeAlpha = 0.09
        static let darkHighlightAlpha = 0.08
        static let reduceMotionFade = 0.12
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Currency.allCases, id: \.self) { currency in
                segment(currency)
            }
        }
        .padding(Metric.trackInset)
        .background(Capsule().fill(MM.surfaceTrack))
        .animation(reduceMotion ? .easeOut(duration: Metric.reduceMotionFade) : MM.softPop, value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("顯示幣別")
    }

    // MARK: - 單段

    private func title(_ currency: Currency) -> String {
        currency == .home ? currency.shortName : currency.chineseName
    }

    private func segment(_ currency: Currency) -> some View {
        let isSelected = currency == selection
        let segmentState = state(currency)
        let minHeight = fillsWidth ? Metric.accessibleHeight : Metric.visualHeight

        return Button {
            onSelect(currency)
        } label: {
            HStack(spacing: 6) {
                Text(title(currency))
                    .font(MM.font(15, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(textColor(currency, isSelected: isSelected, state: segmentState))
                if segmentState == .loading {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: Metric.spinnerSize, height: Metric.spinnerSize)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, Metric.segmentPadding)
            .frame(maxWidth: fillsWidth ? .infinity : nil, minHeight: minHeight)
            .background {
                if isSelected { thumb(currency) }
            }
            .extendedHitArea(vertical: fillsWidth ? 0 : Metric.hitInset)
        }
        .squishy()
        .disabled(segmentState == .loading)
        .accessibilityLabel(accessibilityLabel(currency, state: segmentState))
        .accessibilityHint(segmentState == .available ? "切換後數字會依匯率換算" : "")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func textColor(_ currency: Currency, isSelected: Bool, state: SegmentState) -> Color {
        if isSelected { return currency == .home ? MM.textPrimary : MM.textOnBrand }
        return state == .unavailable ? MM.textTertiary : MM.textSecondary
    }

    private func accessibilityLabel(_ currency: Currency, state: SegmentState) -> String {
        switch state {
        case .available: return currency.chineseName
        case .loading: return "\(currency.chineseName)，匯率載入中"
        case .unavailable: return "\(currency.chineseName)，暫時無法使用，點兩下重試"
        }
    }

    // MARK: - 滑塊

    /// 台幣（預設）安靜中性；外幣用品牌實心＝「你現在不是預設幣別」的提醒。
    /// 暗色不用 drop shadow：靠 hairline＋上緣內高光撐層次（README §6.6）。
    @ViewBuilder
    private func thumb(_ currency: Currency) -> some View {
        Group {
            if currency == .home {
                neutralThumb
            } else {
                Capsule().fill(MM.brandStrong)
            }
        }
        .modifier(ThumbGeometry(reduceMotion: reduceMotion, namespace: thumbSpace))
    }

    private var neutralThumb: some View {
        let isDark = scheme == .dark
        return Capsule()
            .fill(isDark ? MM.surfaceElevated : MM.surfaceCard)
            .overlay(
                Capsule().strokeBorder(isDark ? Color.white.opacity(Metric.darkStrokeAlpha) : MM.hairline, lineWidth: 1)
            )
            .overlay {
                if isDark {
                    Capsule().strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(Metric.darkHighlightAlpha), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
            }
            .shadow(
                color: isDark ? .clear : MM.cardShadowLight.opacity(Metric.thumbShadowAlpha),
                radius: Metric.thumbShadowRadius,
                x: 0,
                y: Metric.thumbShadowY
            )
    }
}

/// 一般：滑塊用 matchedGeometry 在兩段間滑動。
/// Reduce Motion：不滑動，直接換段並淡入。
private struct ThumbGeometry: ViewModifier {
    let reduceMotion: Bool
    let namespace: Namespace.ID

    func body(content: Content) -> some View {
        if reduceMotion {
            content.transition(.opacity)
        } else {
            content.matchedGeometryEffect(id: "currencyThumb", in: namespace)
        }
    }
}
