import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Příprava obrázků přes ImageIO: orientace z EXIF, ořez, zmenšení a otisk pro duplicity.
enum ImageTools {
    /// Obrázek otočený podle EXIF, delší strana nejvýš `maxSide`.
    static func orientedImage(_ data: Data, maxSide: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Výřez (0–1, počátek vlevo nahoře) jako JPEG. Výřez mimo obrázek se ořízne na jeho hranu.
    static func queryJPEG(_ data: Data, crop: CropRect, maxSide: Int = 1200) -> Data? {
        // Nejdřív větší pracovní rozlišení, aby malý výřez neztratil detail.
        guard let image = orientedImage(data, maxSide: 3000) else { return nil }
        let rect = crop.clamped
        let pixels = CGRect(
            x: rect.x * Double(image.width), y: rect.y * Double(image.height),
            width: rect.w * Double(image.width), height: rect.h * Double(image.height)
        ).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard pixels.width >= 8, pixels.height >= 8, let cut = image.cropping(to: pixels) else { return nil }
        return jpeg(cut, maxSide: maxSide)
    }

    static func jpeg(_ image: CGImage, maxSide: Int) -> Data? {
        let scale = min(1, Double(maxSide) / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale)), height = max(1, Int(Double(image.height) * scale))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let flattened = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, flattened, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }

    /// Rozdílový otisk 64 bitů; skoro stejné obrázky se liší v několika bitech.
    static func differenceHash(_ data: Data) -> UInt64? {
        guard let image = orientedImage(data, maxSide: 128) else { return nil }
        var pixels = [UInt8](repeating: 0, count: 9 * 8)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 9, height: 8, bitsPerComponent: 8, bytesPerRow: 9,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: 9, height: 8))
            return true
        }
        guard drawn else { return nil }
        var hash: UInt64 = 0
        for row in 0..<8 {
            for column in 0..<8 {
                hash <<= 1
                if pixels[row * 9 + column] > pixels[row * 9 + column + 1] { hash |= 1 }
            }
        }
        return hash
    }
}

struct CropRect: Hashable, Sendable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static let full = CropRect(x: 0, y: 0, w: 1, h: 1)

    var clamped: CropRect {
        let left = min(max(x, 0), 0.95), top = min(max(y, 0), 0.95)
        return CropRect(x: left, y: top, w: min(max(w, 0.05), 1 - left), h: min(max(h, 0.05), 1 - top))
    }
}
