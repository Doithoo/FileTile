import SwiftUI
import ImageIO
import UniformTypeIdentifiers

nonisolated enum ImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case png = "PNG", jpeg = "JPEG", heic = "HEIC", webp = "WebP", avif = "AVIF"
    case tiff = "TIFF", gif = "GIF", bmp = "BMP"

    var id: Self { self }
    var identifier: String {
        switch self {
        case .png: UTType.png.identifier
        case .jpeg: UTType.jpeg.identifier
        case .heic: UTType.heic.identifier
        case .webp: UTType.webP.identifier
        case .avif: "public.avif"
        case .tiff: UTType.tiff.identifier
        case .gif: UTType.gif.identifier
        case .bmp: UTType.bmp.identifier
        }
    }
    var ext: String { self == .jpeg ? "jpg" : rawValue.lowercased() }

    static let writable: [Self] = {
        let native = Set(CGImageDestinationCopyTypeIdentifiers() as? [String] ?? [])
        return allCases.filter { native.contains($0.identifier) || ($0 == .webp && FileTools.canWriteWebP) }
    }()

    static func inputType(_ url: URL) -> UTType? {
        guard !url.hasDirectoryPath, let type = UTType(filenameExtension: url.pathExtension),
              type.conforms(to: .image) else { return nil }
        return type
    }

    static func choices(for urls: Set<URL>) -> [Self] {
        let types = Set(urls.compactMap(inputType))
        return writable.filter { format in types.contains { $0.identifier != format.identifier } }
    }
}

struct ImageFormatButtons: View {
    let urls: Set<URL>
    let convert: (ImageOutputFormat) -> Void
    var body: some View {
        ForEach(ImageOutputFormat.choices(for: urls)) { format in
            Button(format.rawValue) { convert(format) }
        }
    }
}
