import Foundation
import ImageIO

enum WatchThumbnail {
    // ImageIO decodes only a thumbnail. Re-encode to strip all source metadata
    // before sending small, independently checked parts to the paired watch.
    static func make(_ original: Data) async throws -> Data {
        let error = AssistantIssue("手机已收到原图，未能生成手表预览。请到 iPhone「画图」查看。")
        guard let source = CGImageSourceCreateWithData(original as CFData, nil),
              CGImageSourceGetCount(source) == 1 else { throw error }
        for width in [480, 340, 240] {
            try Task.checkCancellation()
            let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                           kCGImageSourceCreateThumbnailWithTransform: true,
                           kCGImageSourceThumbnailMaxPixelSize: width] as [CFString: Any]
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw error }
            let bytes = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(bytes as CFMutableData, "public.jpeg" as CFString, 1, nil)
            else { throw error }
            let compression = [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
            CGImageDestinationAddImage(dest, frame, compression)
            if CGImageDestinationFinalize(dest), (1...PairedWire.previewLimit).contains(bytes.length) {
                return bytes as Data
            }
        }
        throw error
    }
}
