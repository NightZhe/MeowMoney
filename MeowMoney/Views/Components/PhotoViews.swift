import SwiftUI
import UIKit

// MARK: - 列表縮圖

/// 帳目列最後面的小縮圖。點了用 bottom sheet 開大圖（`PhotoViewerSheet`）。
struct ExpensePhotoThumbnail: View {
    let thumbnailData: Data
    var size: CGFloat = 40

    var body: some View {
        Group {
            if let image = UIImage(data: thumbnailData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                // 縮圖壞掉（理論上不會發生）時給中性底＋圖示，不要整格空白讓人以為沒照片。
                MM.surfaceTrack.overlay(
                    Image(systemName: "photo").foregroundStyle(MM.textTertiary)
                )
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: MM.R.sm, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: MM.R.sm, style: .continuous)
                .strokeBorder(MM.hairline, lineWidth: 1)
        )
    }
}

// MARK: - 看大圖的 bottom sheet

/// 由下往上滑出的照片檢視。關閉方式：右上角 X、點照片以外的背景、或往下拖。
struct PhotoViewerSheet: View {
    let photoData: Data
    var title: String = "照片"

    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 背景整片可點：點照片以外的地方就關閉。
            MM.bgBase
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { dismiss() }
                .accessibilityHidden(true)

            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: MM.R.lg, style: .continuous))
                        .accessibilityLabel(title)
                        .accessibilityAddTraits(.isImage)
                        // 照片本身吃掉點擊：點到照片不算「點背景」，不關閉。
                        .onTapGesture {}
                } else {
                    ProgressView()
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 64)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(MM.textSecondary)
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(MM.surfaceTrack))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .squishy()
            .padding(.top, 14)
            .padding(.trailing, 14)
            .accessibilityLabel("關閉照片")
        }
        .presentationDetents([.fraction(0.82)])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(MM.R.xl)
        .task {
            // 2048px 的 JPEG 在主執行緒解碼會讓 sheet 滑出時卡一下，丟到背景解。
            let data = photoData
            image = await Task.detached(priority: .userInitiated) {
                UIImage(data: data)?.preparingForDisplay()
            }.value
        }
    }
}
