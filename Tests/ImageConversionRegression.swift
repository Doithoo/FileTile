import AppKit
import ImageIO

extension Regression {
    static func conversionFixture(in dir: URL, name: String) throws -> URL {
        let url = dir.appending(path: name)
        let context = CGContext(data: nil, width: 128, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.3, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 128, height: 64))
        let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, context.makeImage()!, nil)
        guard CGImageDestinationFinalize(writer) else { throw FileOperationSafety.failure("PNG fixture failed") }
        return url
    }

    static func imageConversionTests(_ root: URL) throws {
        let dir = try folder(root, "Image formats")
        let png = try conversionFixture(in: dir, name: "样本.png")
        let original = try Data(contentsOf: png)
        var jpg: URL?
        for format in ImageOutputFormat.writable where format != .png {
            let result = FileTools.convert([png], to: format)
            guard result.errors.isEmpty, let url = result.outputs.first,
                  let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let decoded = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw FileOperationSafety.failure("\(format.rawValue) failed to round-trip: \(result.errors)")
            }
            try check(CGImageSourceGetType(src) as String? == format.identifier && decoded.width == 128 && decoded.height == 64,
                      "\(format.rawValue) output decodes with the requested format and original dimensions")
            if format == .jpeg { jpg = url }
        }
        guard let jpeg = jpg else { throw FileOperationSafety.failure("JPEG unavailable") }
        let source = CGImageSourceCreateWithURL(png as CFURL, nil)!
        let rotated = dir.appending(path: "portrait.jpg")
        let jpgWriter = CGImageDestinationCreateWithURL(rotated as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImageFromSource(jpgWriter, source, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
        try check(CGImageDestinationFinalize(jpgWriter), "portrait fixture stores EXIF orientation")
        for format in [ImageOutputFormat.gif, .bmp] {
            guard let url = FileTools.convert([rotated], to: format).outputs.first,
                  let src = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
                throw FileOperationSafety.failure("Missing portrait conversion")
            }
            try check(image.width == 64 && image.height == 128, "portrait orientation is baked into \(format.rawValue) pixels")
        }
        let animation = dir.appending(path: "animated.gif")
        let gifWriter = CGImageDestinationCreateWithURL(animation as CFURL, "com.compuserve.gif" as CFString, 2, nil)!
        for _ in 0..<2 { CGImageDestinationAddImageFromSource(gifWriter, source, 0, nil) }
        try check(CGImageDestinationFinalize(gifWriter), "two-frame GIF fixture encodes")
        let still = FileTools.convert([animation], to: .png)
        try check(still.outputs.first.flatMap { CGImageSourceCreateWithURL($0 as CFURL, nil) }.map(CGImageSourceGetCount) == 1 &&
                  CGImageSourceGetCount(CGImageSourceCreateWithURL(animation as CFURL, nil)!) == 2, "still export preserves animated original")
        let broken = try file(dir, "broken.heic", "not an image")
        let text = try file(dir, "notes.txt")
        let failures = FileTools.convert([png, jpeg, text, broken], to: .png)
        guard let copy = failures.outputs.first, let src = CGImageSourceCreateWithURL(copy as CFURL, nil) else {
            throw FileOperationSafety.failure("No PNG from mixed selection")
        }
        try check(failures.outputs.count == 1 && failures.errors.count == 1 && failures.errors[0].contains("broken.heic")
                  && copy.lastPathComponent == "样本 2.png" && CGImageSourceGetType(src) as String? == "public.png"
                  && CGImageSourceCreateImageAtIndex(src, 0, nil)?.width == 128,
                  "mixed batch skips text and same-format sources, reports unreadable images, and preserves successful copies")
        try check(try Data(contentsOf: png) == original && !FileTools.exists(dir.appending(path: "broken.png"))
                  && !fm.contentsOfDirectory(atPath: dir.path).contains(where: { $0.hasPrefix(".filetile-convert-") }),
                  "outputs never overwrite an original or leave a partially encoded file")
    }
}
