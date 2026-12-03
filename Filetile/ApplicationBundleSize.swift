import Foundation
import CoreServices

nonisolated enum ApplicationBundleSize {
    /// Spotlight reports logical bytes for the entire bundle, unlike stat on the directory.
    static func indexed(_ url: URL) -> Int64? {
        guard let entry = MDItemCreateWithURL(nil, url as CFURL),
              let number = MDItemCopyAttribute(entry, kMDItemFSSize) as? NSNumber,
              number.int64Value > 0 else { return nil }
        // For an unindexed directory Spotlight can return the number of direct
        // children in FSSize (e.g. 1 for Contents), rather than bundle bytes.
        if let nodes = MDItemCopyAttribute(entry, kMDItemFSNodeCount) as? NSNumber,
           number.int64Value == nodes.int64Value { return nil }
        return number.int64Value
    }

    /// Unindexed volumes and newly copied apps still work. Include hidden files and
    /// nested bundles, but never follow links or publish a partial total as complete.
    static func measure(_ url: URL) -> Int64? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileSizeKey, .fileSizeKey]
        var failed = false
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                options: [], errorHandler: { _, _ in failed = true; return false }) else { return nil }
        var bytes: Int64 = 0
        for case let child as URL in files {
            guard !Task.isCancelled, let v = try? child.resourceValues(forKeys: keys) else { return nil }
            if v.isSymbolicLink != true && v.isRegularFile == true {
                guard let size = v.totalFileSize ?? v.fileSize else { return nil }
                bytes += Int64(size)
            }
        }
        return failed || Task.isCancelled ? nil : bytes
    }
}
