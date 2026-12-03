import Foundation

nonisolated enum ArchiveContents {
    struct Node: Identifiable, Sendable {
        let id: String, name: String
        let children: [Node]?
    }
    struct Listing: Sendable {
        let stamp: ArchiveStamp, roots: [Node]
    }
    private static var unverifiable: Error {
        FileOperationSafety.failure(L10n.tr("This archive’s file list cannot be verified."))
    }

    static func list(_ archive: URL, control: TransferControl, stagingParent: URL? = nil) throws -> Listing {
        let stamp = try ArchiveStamp(archive)
        guard let format = ArchiveAddition.format(archive) else { throw unverifiable }
        try ArchiveAddition.checkHeader(archive, format)
        let stage = try ArchiveOperations.stage(in: stagingParent ?? FileManager.default.temporaryDirectory)
        defer { try? FileManager.default.removeItem(at: stage) }
        let paths = try ArchiveAddition.memberPaths(archive, staging: stage, control: control)
        // Archives do not always include explicit entries for parent folders.
        var edges: [String: Set<String>] = [:], folders = Set<String>()
        var seen = Set<String>(), files = Set<String>()
        for path in paths {
            if control.cancelled { throw CancellationError() }
            let parts = path.split(separator: "/").filter { $0 != "." }
            guard parts.count <= 128 else { throw unverifiable }
            if parts.isEmpty || parts.first == "__MACOSX" { continue }
            let full = parts.joined(separator: "/")
            // Two records at the same display path cannot be selected independently.
            guard seen.insert(full).inserted else { throw unverifiable }
            if !path.hasSuffix("/") { files.insert(full) }
            var parent = ""
            for (i, part) in parts.enumerated() {
                let child = parent.isEmpty ? String(part) : parent + "/" + part
                edges[parent, default: []].insert(String(part))
                if i < parts.count - 1 || path.hasSuffix("/") { folders.insert(child) }
                parent = child
            }
            guard edges.count <= 100_000 else { throw unverifiable }
        }
        guard files.isDisjoint(with: folders) else { throw unverifiable }
        func nodes(_ parent: String) -> [Node] {
            (edges[parent] ?? []).map { name in
                let id = parent.isEmpty ? name : parent + "/" + name
                return Node(id: id, name: name, children: folders.contains(id) ? nodes(id) : nil)
            }.sorted {
                if ($0.children != nil) != ($1.children != nil) { return $0.children != nil }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
        guard try ArchiveStamp(archive) == stamp else { throw ArchiveStamp.stale }
        return Listing(stamp: stamp, roots: nodes(""))
    }

    private static func selected(_ path: String, in selection: Set<String>) -> Bool {
        var part = path[...]
        while !part.isEmpty {
            if selection.contains(String(part)) { return true }
            guard let end = part.lastIndex(of: "/") else { break }
            part = part[..<end]
        }
        return false
    }

    /// Match associated Finder metadata against the same logical file or subtree.
    private static func logicalPath(_ path: String) -> String {
        guard path.hasPrefix("__MACOSX/") else { return path }
        let parts = path.dropFirst(9).split(separator: "/")
        guard let name = parts.last, name.hasPrefix("._") else { return parts.joined(separator: "/") }
        return (parts.dropLast() + [name.dropFirst(2)]).joined(separator: "/")
    }

    static func remove(_ selection: Set<String>, from archive: URL, reviewed: ArchiveStamp,
                       control: TransferControl) throws -> ArchiveEditHistory {
        guard !control.cancelled else { throw CancellationError() }
        guard try ArchiveStamp(archive) == reviewed else { throw ArchiveStamp.stale }
        guard !selection.isEmpty, let format = ArchiveAddition.format(archive) else { throw unverifiable }
        try ArchiveAddition.checkHeader(archive, format)
        let fm = FileManager.default, stage = try ArchiveOperations.stage(in: archive.deletingLastPathComponent())
        defer { try? fm.removeItem(at: stage) }
        let candidate = stage.appending(path: "Edited." + format.suffix)
        let paths = try ArchiveAddition.memberPaths(archive, staging: stage, control: control)
        var removed = Set<String>(), kept: [String: Int] = [:]
        for path in paths {
            let key = ArchiveAddition.canonical(path)
            if selected(logicalPath(key), in: selection) { removed.insert(path) }
            else if !key.isEmpty { kept[key, default: 0] += 1 }
        }
        guard !removed.isEmpty else { throw ArchiveStamp.stale }
        let verify = { (url: URL) in
            try ArchiveOperations.run("/usr/bin/tar", ["-xOf", url.path, "--passphrase", UUID().uuidString], in: stage, control: control)
        }
        try verify(archive)
        if format == .zip {
            // zip -d edits a private copy and preserves retained members' compressed data.
            try fm.copyItem(at: archive, to: candidate)
            var batch: [String] = [], bytes = 0
            func flush() throws {
                if !batch.isEmpty {
                    try ArchiveOperations.run("/usr/bin/zip", ["-q", "-d", "-nw", candidate.path, "--"] + batch, in: stage, control: control)
                    batch.removeAll(keepingCapacity: true); bytes = 0
                }
            }
            for path in removed {
                if bytes + path.utf8.count > 64_000 { try flush() }
                batch.append(path); bytes += path.utf8.count + 8
            }
            try flush()
        } else {
            // Removing a hard link's data-bearing target can leave an apparently
            // readable TAR whose remaining link cannot be extracted.
            if format != .sevenZip {
                let details = stage.appending(path: "entry-types")
                try ArchiveOperations.run("/usr/bin/tar", ["-tvf", archive.path], in: stage, output: details, control: control)
                guard (try details.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) <= 64 * 1024 * 1024 else { throw unverifiable }
                for line in try String(contentsOf: details, encoding: .utf8).split(separator: "\n") where line.first == "h" {
                    let parts = line.components(separatedBy: " link to ")
                    guard parts.count == 2, !selected(ArchiveAddition.canonical(parts[1]), in: selection) else {
                        throw FileOperationSafety.failure(L10n.tr("This TAR contains a hard link to the selected contents. The archive was kept unchanged."))
                    }
                }
            }
            let patterns = stage.appending(path: "excluded-paths")
            let exclusions = Set(removed.map { path in
                "^" + ArchiveAddition.canonical(path).map { "*?[]\\^$".contains($0) ? "\\" + String($0) : String($0) }.joined() + "$"
            })
            try exclusions.joined(separator: "\n").write(to: patterns, atomically: false, encoding: .utf8)
            try ArchiveOperations.run("/usr/bin/tar", ["-cf", candidate.path] + (format.tarOptions ?? []) +
                                      ["-X", patterns.path, "@" + archive.path], in: stage, control: control)
        }
        guard try ArchiveAddition.manifest(candidate, staging: stage, control: control) == kept else { throw unverifiable }
        try verify(candidate)
        return try ArchiveAddition.commit(candidate, archive: archive, initial: reviewed, control: control)
    }
}
