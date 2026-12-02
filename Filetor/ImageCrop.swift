import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// All editor coordinates are pixels, measured from the top-left of the upright image.
nonisolated enum CropGeometry {
    enum Handle: CaseIterable { case topLeft, topRight, bottomLeft, bottomRight
        var left: Bool { self == .topLeft || self == .bottomLeft }
        var top: Bool { self == .topLeft || self == .topRight }
        func point(in box: CGRect) -> CGPoint {
            CGPoint(x: left ? box.minX : box.maxX, y: top ? box.minY : box.maxY)
        }
    }

    static func centered(in bounds: CGRect, ratio: CGFloat?) -> CGRect {
        guard let ratio else { return bounds }
        let width = min(bounds.width, bounds.height * ratio), height = width / ratio
        return snapped(CGRect(x: bounds.midX - width/2, y: bounds.midY - height/2, width: width, height: height), in: bounds)
    }

    static func moved(_ box: CGRect, delta: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(x: min(max(0, (box.minX + delta.width).rounded()), bounds.width - box.width),
               y: min(max(0, (box.minY + delta.height).rounded()), bounds.height - box.height),
               width: box.width, height: box.height)
    }

    static func resized(anchor: CGPoint, toward point: CGPoint, handle: Handle, ratio: CGFloat?, in bounds: CGRect) -> CGRect {
        let dx = (point.x - anchor.x) * (handle.left ? -1 : 1)
        let dy = (point.y - anchor.y) * (handle.top ? -1 : 1)
        let maxW = handle.left ? anchor.x : bounds.maxX - anchor.x
        let maxH = handle.top ? anchor.y : bounds.maxY - anchor.y
        var w = min(max(1, dx), maxW), h = min(max(1, dy), maxH)
        if let ratio {
            w = min(max(1, (dx * ratio + dy) * ratio / (ratio * ratio + 1)), maxW, maxH * ratio)
            h = w / ratio
        }
        return snapped(CGRect(x: handle.left ? anchor.x-w : anchor.x, y: handle.top ? anchor.y-h : anchor.y,
                              width: w, height: h), in: bounds)
    }

    private static func snapped(_ r: CGRect, in bounds: CGRect) -> CGRect {
        let x = min(max(0, r.minX.rounded()), bounds.maxX-1), y = min(max(0, r.minY.rounded()), bounds.maxY-1)
        return CGRect(x: x, y: y, width: max(1, min(bounds.maxX, r.maxX.rounded())-x),
                      height: max(1, min(bounds.maxY, r.maxY.rounded())-y))
    }
}

nonisolated enum ImageCrop {
    struct Source: Equatable, Sendable {
        let size: CGSize
        let orientation: Int
        let type: String
        let frames: Int
        let modified: Date?
        let fileSize: Int?
        var format: ImageOutputFormat {
            // Keep common photographic/transparent formats. Other sources export a still PNG.
            [.jpeg, .heic, .png, .tiff].first { $0.identifier == type && ImageOutputFormat.writable.contains($0) } ?? .png
        }
    }

    struct Preview: Sendable {
        let source: Source
        let image: CGImage
    }

    static func target(_ selection: Set<URL>) -> URL? {
        guard selection.count == 1, let url = selection.first, ImageOutputFormat.inputType(url) != nil else { return nil }
        return url
    }

    private static func inspect(_ url: URL) throws -> (CGImageSource, Source) {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(src) > 0, let type = CGImageSourceGetType(src) as String?,
              let props = CGImageSourceCopyPropertiesAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { throw FileOperationSafety.failure(L10n.tr("Could not read the image.")) }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        let swaps = (5...8).contains(orientation)
        let file = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return (src, Source(size: CGSize(width: swaps ? h : w, height: swaps ? w : h), orientation: orientation,
                            type: type, frames: CGImageSourceGetCount(src), modified: file.contentModificationDate, fileSize: file.fileSize))
    }

    private static func upright(_ src: CGImageSource, maxSide: Int) throws -> CGImage {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxSide]
        guard let image = CGImageSourceCreateThumbnailAtIndex(src, CGImageSourceGetPrimaryImageIndex(src), options as CFDictionary)
        else { throw FileOperationSafety.failure(L10n.tr("Could not read the image.")) }
        return image
    }

    static func preview(_ url: URL) throws -> Preview {
        let (src, info) = try inspect(url)
        return try Preview(source: info, image: upright(src, maxSide: min(1600, Int(max(info.size.width, info.size.height)))))
    }

    static func validOutput(_ w: Int, _ h: Int) -> Bool {
        (1...32768).contains(w) && (1...32768).contains(h) && w * h <= 80_000_000
    }

    static func save(_ url: URL, source: Source, crop: CGRect, width: Int, height: Int) throws -> URL {
        let (src, current) = try inspect(url)
        guard current == source else { throw FileOperationSafety.failure(L10n.tr("The image has changed. Reopen the editor.")) }
        guard validOutput(width, height), crop.width >= 1, crop.height >= 1,
              CGRect(origin: .zero, size: source.size).contains(crop), crop.integral == crop else {
            throw FileOperationSafety.failure(L10n.tr("Invalid crop or output dimensions."))
        }
        guard source.size.width * source.size.height <= 120_000_000 else {
            throw FileOperationSafety.failure(L10n.tr("This image is too large to edit."))
        }
        let original = try upright(src, maxSide: Int(max(source.size.width, source.size.height)))
        guard original.width == Int(source.size.width), original.height == Int(source.size.height),
              var image = original.cropping(to: crop) else { throw FileOperationSafety.failure(L10n.tr("Could not read the image.")) }
        if width != image.width || height != image.height {
            let rgb = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
            guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
                throw FileOperationSafety.failure(L10n.tr("Could not write the image."))
            }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            guard let resized = ctx.makeImage() else { throw FileOperationSafety.failure(L10n.tr("Could not write the image.")) }
            image = resized
        }
        let folder = url.deletingLastPathComponent(), format = source.format
        let stage = folder.appending(path: ".filetile-crop-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: stage) }
        let temp = stage.appending(path: "copy." + format.ext)
        guard let writer = CGImageDestinationCreateWithURL(temp as CFURL, format.identifier as CFString, 1, nil) else {
            throw FileOperationSafety.failure(L10n.tr("This format cannot be written."))
        }
        CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw FileOperationSafety.failure(L10n.tr("Could not write the image.")) }
        let dest = FileTools.unique(folder.appending(path: url.deletingPathExtension().lastPathComponent + "-cropped." + format.ext))
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }
}
