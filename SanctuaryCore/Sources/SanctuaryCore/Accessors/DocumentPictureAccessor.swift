import Foundation

/// Draws the small picture of a document. Photos and videos get theirs from Photos.
public protocol DocumentPictureAccessor: Sendable {
    /// A JPEG of the first page of a PDF. Nil when it cannot be drawn, such as a damaged or password-protected one.
    func firstPage(of url: URL) -> Data?
}

#if canImport(CoreGraphics) && canImport(ImageIO)
import CoreGraphics
import ImageIO

/// The web app draws by the same rules.
public struct CoreGraphicsDocumentPictureAccessor: DocumentPictureAccessor {
    static let shortSide: CGFloat = 320
    static let longestSide: CGFloat = 1280
    static let quality = 0.7

    public init() {}

    public func firstPage(of url: URL) -> Data? {
        guard let document = CGPDFDocument(url as CFURL), document.isUnlocked, let page = document.page(at: 1)
        else { return nil }
        let box = page.getBoxRect(.cropBox)
        guard box.width > 0, box.height > 0 else { return nil }
        // As the page is shown, turned the way it says.
        let turned = abs(Int(page.rotationAngle)) % 180 == 90
        let shown = CGSize(width: turned ? box.height : box.width, height: turned ? box.width : box.height)
        var scale = Self.shortSide / min(shown.width, shown.height)
        scale = min(scale, Self.longestSide / max(shown.width, shown.height))
        let width = max(1, Int((shown.width * scale).rounded()))
        let height = max(1, Int((shown.height * scale).rounded()))
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: CGFloat(width) / shown.width, y: CGFloat(height) / shown.height)
        // This turns and places the page, but never enlarges it, so the enlarging is done above.
        context.concatenate(
            page.getDrawingTransform(
                .cropBox, rect: CGRect(origin: .zero, size: shown), rotate: 0, preserveAspectRatio: true))
        context.clip(to: box)
        context.drawPDFPage(page)
        return context.makeImage().flatMap(Self.jpeg)
    }

    private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        let options = [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
#endif
