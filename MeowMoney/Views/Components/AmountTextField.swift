import SwiftUI
import UIKit

/// 金額輸入框。包 `UITextField` 的原因：SwiftUI 的 `TextField` 在 iOS 17 沒有 selection，
/// 重排千分位時整串被換掉、游標會跳到最尾（在 ₩10,000 中間插 5、7 會變成 1,050,007）。
/// 這裡在 delegate 內用 `CurrencyDisplayFormat.applyEdit` 重排並還原游標。
/// 文字由呼叫方持有：`text` 是目前要顯示的字，使用者每次編輯都經 `onEdit` 回報整理後的新字。
struct AmountTextField: UIViewRepresentable {
    let text: String
    let currency: Currency
    let isIncome: Bool
    @Binding var isFocused: Bool
    let accessibilityLabelText: String
    let accessibilityValueText: String
    let onEdit: (String) -> Void

    private enum Metric {
        static let fontSize: CGFloat = 44
        static let minimumScale: CGFloat = 0.4
    }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.keyboardType = .decimalPad
        field.textAlignment = .center
        field.font = MM.uiFont(Metric.fontSize, .heavy, relativeTo: .largeTitle)
        field.adjustsFontForContentSizeCategory = true
        field.adjustsFontSizeToFitWidth = true
        field.minimumFontSize = Metric.fontSize * Metric.minimumScale
        field.placeholder = "0"
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.isAccessibilityElement = true
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if field.text != text {
            field.text = text
        }
        field.textColor = UIColor(isIncome ? MM.income : MM.textPrimary)
        field.accessibilityLabel = accessibilityLabelText
        field.accessibilityValue = accessibilityValueText

        if isFocused, !field.isFirstResponder {
            DispatchQueue.main.async { field.becomeFirstResponder() }
        } else if !isFocused, field.isFirstResponder {
            DispatchQueue.main.async { field.resignFirstResponder() }
        }
    }

    /// 寬度服從父層（外層用看不見的 Text 決定寬度，長數字靠縮字不撐版）。
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        let height = uiView.font?.lineHeight ?? Metric.fontSize
        return CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width, height: ceil(height))
    }

    /// 輸入框被移出畫面（存檔後換成「記好了」）時主動收鍵盤，否則鍵盤會殘留到整張 sheet 收掉。
    static func dismantleUIView(_ field: UITextField, coordinator: Coordinator) {
        field.resignFirstResponder()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AmountTextField

        init(_ parent: AmountTextField) { self.parent = parent }

        func textField(_ textField: UITextField, shouldChangeCharactersIn range: NSRange, replacementString string: String) -> Bool {
            guard let edit = CurrencyDisplayFormat.applyEdit(
                old: textField.text ?? "",
                range: range,
                replacement: string,
                currency: parent.currency
            ) else {
                // 超過位數／小數上限：整個拒絕，原文字與游標不動，給一下輕微回饋。
                UINotificationFeedbackGenerator().notificationOccurred(.warning)
                return false
            }
            textField.text = edit.text
            if let position = textField.position(from: textField.beginningOfDocument, offset: edit.caret) {
                textField.selectedTextRange = textField.textRange(from: position, to: position)
            }
            parent.onEdit(edit.text)
            return false
        }

        func textFieldDidBeginEditing(_ textField: UITextField) {
            setFocus(true)
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            setFocus(false)
        }

        private func setFocus(_ value: Bool) {
            DispatchQueue.main.async {
                if self.parent.isFocused != value { self.parent.isFocused = value }
            }
        }
    }
}
