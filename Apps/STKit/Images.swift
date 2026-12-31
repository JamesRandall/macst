#if canImport(CoreGraphics)
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension CGImage {
    /// From the core's RGBA pixels.
    public static func pixels(_ px: [UInt32], width: Int, height: Int, alpha: Bool = false) -> CGImage? {
        guard px.count >= width * height, width > 0, height > 0,
              let provider = CGDataProvider(data: px.withUnsafeBytes { Data($0) } as CFData) else { return nil }
        let a: CGImageAlphaInfo = alpha ? .last : .noneSkipLast
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: a.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public func scaled(_ width: Int, _ height: Int) -> CGImage? {
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = .none
        c.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return c.makeImage()
    }
    public var png: Data? {
        let d = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(d, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, self, nil)
        return CGImageDestinationFinalize(dest) ? d as Data : nil
    }
}

extension Picture {
    public var image: CGImage? { CGImage.pixels(pixels, width: width, height: rows) }

    /// Part of it (what a monitor shows, if not told) in its proper shape: every line twice, but for the mono monitor's.
    public func image(of a: Area? = nil) -> CGImage? {
        let a = a ?? screen
        let w = Int(a.width), h = Int(a.height * lineHeight)
        guard let part = image?.cropping(to: CGRect(x: a.x, y: a.y, width: a.width, height: a.height)),
              let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        c.interpolationQuality = isNTSC ? .medium : .none
        c.draw(part, in: CGRect(x: 0, y: 0, width: w, height: h))
        return c.makeImage()
    }
}
#endif
