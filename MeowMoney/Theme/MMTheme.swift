import SwiftUI
import UIKit

/// 2.0 Design tokens。顏色全部來自 Asset Catalog（Light／Dark 兩個外觀，會自動跟隨系統），
/// 取代 `Cute` 的顏色定義。依據
/// `ProjectDesignGuide/04-MeowMoney2.0-DesignSystem/README.md` §2 與 `implementation.md` §1。
///
/// `Cute`（見 `CuteTheme.swift`）刻意保留、不刪除、不改值——
/// `Models/ExpenseCategory.swift` 的分類色還依賴它，Models 不在本次改動範圍內。
enum MM {

    // MARK: - 表面

    static let bgBase       = Color("bg/base")
    static let surfaceCard  = Color("surface/card")
    static let surfaceTrack = Color("surface/track")
    /// 浮起層，暗色四階明度梯的第三階（README §2）。**只在 Dark 用**——Light 沒有對應值，
    /// 這個 token 就是一個單一色值（不是 Light/Dark 對），呼叫端自行判斷何時用它，
    /// 不要期待它像其他 token 一樣自動跟系統外觀切換。
    static let surfaceElevated = Color("surface/elevated")
    static let hairline     = Color("border/hairline")

    // MARK: - 文字

    static let textPrimary   = Color("text/primary")
    static let textSecondary = Color("text/secondary")
    /// 對比僅 4.36:1（Light），只能用在 ≥18pt 的文字。
    static let textTertiary  = Color("text/tertiary")
    /// 放在會隨模式翻轉深淺的品牌填色上（例如 `brandStrong` 實心按鈕、`income` 填色）。
    /// 不要跟 `onFill` 混用——那個兩模式都是深色，用在 `brandFill`/`micStart`/`micEnd` 上。
    static let textOnBrand = Color("text/on-brand")

    // MARK: - 品牌（用途不可互換，見 README §2「兩個 on- token 不要搞混」）

    /// 純裝飾填色（麥克風光暈環）。**禁止放字或圖示**：對白字只有 1.99:1。
    static let brandFill = Color("brand/primary-fill")
    /// 實心按鈕填色，配 `textOnBrand`。
    static let brandStrong = Color("brand/primary-strong")
    /// 品牌色當可點文字用（連結、選中態文字）。
    static let brandText = Color("brand/primary-text")
    static let micStart = Color("brand/mic-grad-start")
    static let micEnd = Color("brand/mic-grad-end")
    /// 放在淺色品牌填色（`micStart`/`micEnd`/`brandFill`）上的圖示色。兩模式都是深色 `#1A1310`。
    static let onFill = Color("brand/on-fill")

    // MARK: - 狀態

    static let expense = Color("state/expense")
    static let income  = Color("state/income")
    static let warning = Color("state/warning")

    // MARK: - 玻璃（Glass實作規格.md §0；只用 Regular 變體，Clear/dim 本次不適用）

    /// iOS 17–25 降級軌的玻璃容器填色（真玻璃軌用 `.glassEffect` 自帶填色，不需要這個 token）。
    static let glassRegularFill = Color("glass/regular-fill")
    /// 降級軌玻璃容器的描邊（Dark 專用；Light 降級軌沿用 `MM.hairline`，見 Glass 規格 §2.2）。
    static let glassRegularStroke = Color("glass/regular-stroke")

    /// Light 模式卡片陰影色（暖褐，README §1.3）。不是 Asset Catalog token——
    /// 陰影色本來就不用跟隨 Dark（Dark 完全不用陰影），沒有理由為它建 Color Set。
    /// 集中定義在這裡，view 檔一律引用這個，不要各自寫 `Color(hex:)` 常數。
    static let cardShadowLight = Color(hex: 0x7A4A38)

    // MARK: - 圓角（2026-08-21 質感修正後收緊；同心規則：外 = 內 + padding）

    enum R {
        /// 分類圖示底（原本是正圓，改圓角方）
        static let chip: CGFloat = 12
        static let sm: CGFloat = 12
        /// 列表列、按鈕
        static let md: CGFloat = 14
        /// 卡片
        static let lg: CGFloat = 18
        /// Sheet（HIG 要求 sheet 圓角放大，這個不收）
        static let xl: CGFloat = 34
    }

    // MARK: - 字級

    /// 字級一律綁 Dynamic Type：用 `UIFontMetrics` 依 `relativeTo` 的文字樣式縮放，
    /// **不是**寫死的固定 size（`Cute.font()` 是固定 size，不會隨系統字級變化）。
    static func font(
        _ size: CGFloat,
        _ weight: Font.Weight = .semibold,
        relativeTo style: Font.TextStyle = .body
    ) -> Font {
        Font(uiFont(size, weight, relativeTo: style))
    }

    /// `font()` 的 UIKit 版（UIViewRepresentable 包的 UITextField 用），同一條 Dynamic Type 曲線。
    static func uiFont(
        _ size: CGFloat,
        _ weight: Font.Weight = .semibold,
        relativeTo style: Font.TextStyle = .body
    ) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: weight.uiWeight)
        let roundedDescriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let rounded = UIFont(descriptor: roundedDescriptor, size: size)
        return UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: rounded)
    }

    /// 導覽層 chrome 專用（目前只有 tab bar 用）：跟 `font()` 一樣綁 Dynamic Type，
    /// 但封頂在 `.extraExtraExtraLarge`（最大的非 Accessibility 級距）。
    /// tab bar 是固定高度的浮動膠囊，AX 級距（放大到 310%）下 icon+雙行文字會把
    /// 膠囊撐爆、文字溢出到膠囊外——這是導航層 chrome 該有的「有上限地跟隨」，
    /// 不是內容層，內容層（金額、標題、列表）一律用 `font()`、不封頂。
    /// 用 `UIFontMetrics(compatibleWith:)` 而不是 SwiftUI `.dynamicTypeSize()`：
    /// 後者只影響 SwiftUI 原生解析 Dynamic Type 的路徑，`font()`／`navFont()` 是
    /// 手動呼叫 `UIFontMetrics`，讀的是全域 trait collection，`.dynamicTypeSize()`
    /// modifier 對它不生效。
    static func navFont(
        _ size: CGFloat,
        _ weight: Font.Weight = .semibold,
        relativeTo style: Font.TextStyle = .body
    ) -> Font {
        let base = UIFont.systemFont(ofSize: size, weight: weight.uiWeight)
        let roundedDescriptor = base.fontDescriptor.withDesign(.rounded) ?? base.fontDescriptor
        let rounded = UIFont(descriptor: roundedDescriptor, size: size)
        let current = UIApplication.shared.preferredContentSizeCategory
        let capped = current.isAccessibilityCategory ? .extraExtraExtraLarge : current
        let traits = UITraitCollection(preferredContentSizeCategory: capped)
        let scaled = UIFontMetrics(forTextStyle: style.uiTextStyle).scaledFont(for: rounded, compatibleWith: traits)
        return Font(scaled)
    }

    /// 依 Dynamic Type 縮放任意數值（不只字型，例如高度、bleed 用的 padding）。
    /// 用在 `RecordsView` 的 `List` sticky header：`.plain` 樣式會把 section header
    /// 浮動釘在頂端（UITableView 既有行為），但它在捲動路徑上真正保留的空間來自
    /// `.environment(\.defaultMinListHeaderHeight)`——這個值如果是寫死常數，字級衝到
    /// AX5 時 header 的實際渲染高度會遠超過保留空間，導致捲到底下的那一列從 header
    /// 「後面」穿出來，兩者文字疊在一起（2026-09-10 模擬器重現：AX5 捲動時「今天」
    /// 跟第一列「餐飲 -400」重疊）。用 `UIFontMetrics(forTextStyle:).scaledValue(for:)`
    /// 讓保留空間跟著同一條字級曲線走，不封頂（內容層規則，跟 `navFont` 的導覽層
    /// 封頂邏輯不同）。
    static func scaledValue(base: CGFloat, relativeTo style: Font.TextStyle = .subheadline) -> CGFloat {
        UIFontMetrics(forTextStyle: style.uiTextStyle).scaledValue(for: base)
    }

    /// 動畫（沿用 1.0 的手感值，非顏色 token，不受 Dark Mode 影響）
    static let bouncy = Animation.spring(response: 0.42, dampingFraction: 0.62)
    static let softPop = Animation.spring(response: 0.3, dampingFraction: 0.7)
}

private extension Font.Weight {
    var uiWeight: UIFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .regular: .regular
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}

private extension Font.TextStyle {
    var uiTextStyle: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .body: .body
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

// MARK: - 卡片層次（README §1.3／implementation.md §4）

/// Light：收斂陰影 + hairline。Dark：**禁止陰影**，改 hairline(白 6–9%) + 上緣內高光。
/// iOS 17 降級：用固定圓角 `RoundedRectangle`，不用 `ConcentricRectangle`（26+ API，見 §1.5）。
///
/// 泛型化到任意 `InsettableShape`（2026-09-01，驗收退回 BUG-3 順手做）：
/// 月份切換器原本用膠囊＋玻璃，改回內容層卡片規則後，需要同一套 hairline／
/// 上緣高光／陰影邏輯套在 `Capsule` 而不是 `RoundedRectangle` 上——泛型化避免
/// 在 StatsView 裡重複刻一份一樣的裸色碼／裸數字。
struct MMSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    var shape: S
    var padding: CGFloat
    /// true＝卡片級陰影收斂值；false＝列表列／膠囊級（更收斂）。
    var isCard: Bool

    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background(shape.fill(MM.surfaceCard))
            .overlay(
                shape.strokeBorder(
                    scheme == .dark ? Color.white.opacity(0.08) : MM.hairline,
                    lineWidth: 1
                )
            )
            .overlay {
                if scheme == .dark {
                    // 上緣內高光：模擬光從上方打在邊緣，取代暗色下失效的陰影。
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [.white.opacity(0.08), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 1
                    )
                }
            }
            .shadow(
                color: scheme == .dark ? .clear : MM.cardShadowLight.opacity(isCard ? 0.10 : 0.07),
                radius: isCard ? 14 : 8,
                x: 0,
                y: isCard ? 4 : 2
            )
    }
}

extension View {
    /// 卡片（`summaryCard`／`balanceCard`／`breakdown` 這類容器）。
    func mmCard(padding: CGFloat = 20, cornerRadius: CGFloat = MM.R.lg) -> some View {
        modifier(MMSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), padding: padding, isCard: true))
    }

    /// 列表列（`ExpenseRow`），陰影更收斂。
    func mmRow(padding: CGFloat = 14, cornerRadius: CGFloat = MM.R.md) -> some View {
        modifier(MMSurface(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), padding: padding, isCard: false))
    }

    /// 膠囊版列級容器（`StatsView` 月份切換器）：內容一路隨頁面捲動、
    /// 背後永遠是純色底，沒有東西可折射，玻璃在此無意義——改用跟卡片/列
    /// 同一套 hairline＋陰影規則，只是形狀換成 `Capsule`（驗收退回 BUG-3）。
    func mmPill(padding: CGFloat = 0) -> some View {
        modifier(MMSurface(shape: Capsule(), padding: padding, isCard: false))
    }

    /// 分組列表內的單列（材質版視覺規格 §2.2）：無 fill／無陰影／無 hairline，
    /// 純粹負責 padding。外層分組容器（`mmCard(padding: 0)`）才是視覺邊界，
    /// 列與列之間靠 `Divider()` 分隔，個別列不再各自套殼。
    func mmListItem(padding: CGFloat = 0) -> some View {
        self.padding(padding)
    }

    /// `RecordsView` 帳本列表：每一列仍是獨立的 List row（`.onDelete`／滑動刪除才有作用），
    /// 但視覺上要接成「整天一張卡」——`isFirst`／`isLast` 決定這一列該圓哪個角，
    /// 中間列四角都是 0，兩者皆真（單列卡）就四角都圓。跟 `mmCard`／`mmRow` 同一套
    /// fill／hairline／Dark 上緣高光（`MMSurface`），只是形狀換成依位置算的
    /// `UnevenRoundedRectangle`，且用 `isCard: false` 的收斂陰影值——List 環境裡每列
    /// 有各自的 row bounds，陰影會被裁在自己的列高裡，接起來的中間列因此看不太出來，
    /// 但跟其他列表列（`mmRow`）維持同一套規則，不用另外發明一份不畫陰影的版本
    /// （2026-09-08，恢復滑動刪除的同時保留材質版整天一張卡視覺）。
    func mmGroupedRow(isFirst: Bool, isLast: Bool) -> some View {
        let radius = MM.R.lg
        let shape = UnevenRoundedRectangle(
            topLeadingRadius: isFirst ? radius : 0,
            bottomLeadingRadius: isLast ? radius : 0,
            bottomTrailingRadius: isLast ? radius : 0,
            topTrailingRadius: isFirst ? radius : 0,
            style: .continuous
        )
        return modifier(MMSurface(shape: shape, padding: 0, isCard: false))
    }
}
