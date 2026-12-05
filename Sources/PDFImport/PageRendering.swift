import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

enum PageRenderer {
    /// Renders an entire `PDFPage` (using `.cropBox`) to an RGB `CGImage` at `scale`.
    static func renderPage(_ page: PDFPage, scale: CGFloat = 2.0) -> CGImage? {
        let crop = page.bounds(for: .cropBox)
        let width = max(1, Int((crop.width * scale).rounded()))
        let height = max(1, Int((crop.height * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .cropBox, to: ctx)
        return ctx.makeImage()
    }

    /// Crops `region` (in cropBox-normalized PDF coordinates, bottom-left origin) at `scale` and writes PNG to `assetsDir/relativePath`.
    @discardableResult
    static func saveCroppedPNG(
        page: PDFPage,
        region: CGRect,
        scale: CGFloat = 3.0,
        assetsDir: URL,
        relativePath: String
    ) -> Bool {
        let crop = page.bounds(for: .cropBox)
        let pageLocal = CGRect(origin: .zero, size: crop.size)
        let padded = region.insetBy(dx: -4, dy: -4).intersection(pageLocal)
        guard !padded.isNull, padded.width >= 4, padded.height >= 4 else { return false }

        let pixelW = max(1, Int((padded.width * scale).rounded()))
        let pixelH = max(1, Int((padded.height * scale).rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelW, height: pixelH))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -padded.minX, y: -padded.minY)
        page.draw(with: .cropBox, to: ctx)

        guard let image = ctx.makeImage() else { return false }
        let outURL = assetsDir.appendingPathComponent(relativePath)
        do {
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard let dest = CGImageDestinationCreateWithURL(outURL as CFURL, UTType.png.identifier as CFString, 1, nil) else {
                return false
            }
            CGImageDestinationAddImage(dest, image, nil)
            return CGImageDestinationFinalize(dest)
        } catch {
            return false
        }
    }
}
