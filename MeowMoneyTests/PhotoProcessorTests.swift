import XCTest
import UIKit
import ImageIO
@testable import MeowMoney

final class PhotoProcessorTests: XCTestCase {

    private func makeJPEG(width: Int, height: Int, orientation: UIImage.Orientation = .up) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
            UIColor.red.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        let oriented = UIImage(cgImage: image.cgImage!, scale: 1, orientation: orientation)
        return oriented.jpegData(compressionQuality: 0.9)!
    }

    private func pixelSize(_ data: Data) -> CGSize {
        let image = UIImage(data: data)!
        return CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
    }

    func testLargePhotoIsDownscaledToMaxLongEdge() throws {
        let result = try XCTUnwrap(PhotoProcessor.process(makeJPEG(width: 4000, height: 3000)))
        let full = pixelSize(result.fullData)
        XCTAssertEqual(max(full.width, full.height), CGFloat(PhotoProcessor.fullMaxPixel))
        XCTAssertEqual(full.width / full.height, 4.0 / 3.0, accuracy: 0.01, "要維持原比例")
        let thumb = pixelSize(result.thumbnailData)
        XCTAssertEqual(max(thumb.width, thumb.height), CGFloat(PhotoProcessor.thumbnailMaxPixel))
    }

    func testSmallPhotoIsNotUpscaled() throws {
        let result = try XCTUnwrap(PhotoProcessor.process(makeJPEG(width: 100, height: 80)))
        let full = pixelSize(result.fullData)
        XCTAssertEqual(full.width, 100)
        XCTAssertEqual(full.height, 80)
    }

    func testExifOrientationIsAppliedSoPortraitStaysPortrait() throws {
        // 感光元件存的是橫的 400×300，EXIF 說要轉 90°：處理後應該變成直的 300×400。
        let result = try XCTUnwrap(PhotoProcessor.process(makeJPEG(width: 400, height: 300, orientation: .right)))
        let full = pixelSize(result.fullData)
        XCTAssertLessThan(full.width, full.height)
    }

    func testLocationMetadataIsStripped() throws {
        // 造一張帶 GPS 的 JPEG（隱私政策承諾不保留拍攝地點）。
        let plain = makeJPEG(width: 400, height: 300)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(plain as CFData, nil))
        let output = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil))
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 25.0330, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 121.5654, kCGImagePropertyGPSLongitudeRef: "E",
        ]
        CGImageDestinationAddImageFromSource(dest, source, 0, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        let withGPS = output as Data
        XCTAssertNotNil(properties(withGPS)[kCGImagePropertyGPSDictionary], "前提：測試圖要真的帶 GPS")

        let result = try XCTUnwrap(PhotoProcessor.process(withGPS))
        XCTAssertNil(properties(result.fullData)[kCGImagePropertyGPSDictionary])
        XCTAssertNil(properties(result.thumbnailData)[kCGImagePropertyGPSDictionary])
    }

    private func properties(_ data: Data) -> [CFString: Any] {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return [:] }
        return props
    }

    func testNonImageDataReturnsNil() {
        XCTAssertNil(PhotoProcessor.process(Data("不是圖片".utf8)))
        XCTAssertNil(PhotoProcessor.process(Data()))
    }

    func testSetPhotoWritesAndClearsBothFieldsTogether() throws {
        let expense = Expense(amount: 120, category: .food)
        let photo = try XCTUnwrap(PhotoProcessor.process(makeJPEG(width: 400, height: 300)))
        expense.setPhoto(photo)
        XCTAssertTrue(expense.hasPhoto)
        XCTAssertEqual(expense.photoThumbnailData, photo.thumbnailData)
        expense.setPhoto(nil)
        XCTAssertFalse(expense.hasPhoto)
        XCTAssertNil(expense.photoThumbnailData)
    }
}
