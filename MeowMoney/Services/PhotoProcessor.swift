import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 壓好的一張照片：存檔用的大圖＋列表用的縮圖。
struct ProcessedPhoto: Equatable {
    let fullData: Data
    let thumbnailData: Data
}

/// 把使用者挑的／拍的照片壓成可存檔的大小。
///
/// 用 ImageIO 直接從原始資料取縮圖（`CGImageSourceCreateThumbnailAtIndex`），
/// 不先整張解碼成 UIImage——手機原圖 4800 萬畫素解碼要吃上百 MB 記憶體。
/// `kCGImageSourceCreateThumbnailWithTransform` 會套用 EXIF 方向，直拍的照片不會躺著。
enum PhotoProcessor {
    /// 存檔大圖的長邊上限（px）。2048 在 iPhone 全螢幕檢視夠清楚，一張約 300–600KB。
    static let fullMaxPixel = 2048
    /// 列表縮圖的長邊上限（px）。列表上顯示 40pt，@3x 是 120px，留一點餘裕。
    static let thumbnailMaxPixel = 180

    /// 回傳 nil 代表資料不是可解碼的圖片（壞檔、非圖片格式）。
    static func process(_ data: Data) -> ProcessedPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let full = jpeg(from: source, maxPixel: fullMaxPixel, quality: 0.8),
              let thumb = jpeg(from: source, maxPixel: thumbnailMaxPixel, quality: 0.75)
        else { return nil }
        return ProcessedPhoto(fullData: full, thumbnailData: thumb)
    }

    private static func jpeg(from source: CGImageSource, maxPixel: Int, quality: Double) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output, UTType.jpeg.identifier as CFString, 1, nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination, image,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
