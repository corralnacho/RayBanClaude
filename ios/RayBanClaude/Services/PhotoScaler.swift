import UIKit

/// Makes a photo small enough to get through a slow connection quickly. Text stays readable for Claude.
enum PhotoScaler {
    /// Photos below this size are sent as they are
    private static let smallEnough = 250_000
    private static let maxSide: CGFloat = 1280
    private static let quality: CGFloat = 0.7

    static func shrink(_ data: Data) -> Data {
        guard data.count > smallEnough, let image = UIImage(data: data) else { return data }
        let width = image.size.width * image.scale
        let height = image.size.height * image.scale
        let factor = min(1, maxSide / max(width, height, 1))
        let target = CGSize(width: (width * factor).rounded(), height: (height * factor).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let small = UIGraphicsImageRenderer(size: target, format: format).jpegData(withCompressionQuality: quality) { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return small.count < data.count ? small : data
    }
}
