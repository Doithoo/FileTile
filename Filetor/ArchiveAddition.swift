import Foundation
import Darwin

/// Edit a private sibling, never unpack untrusted members into the user's folders.
nonisolated enum ArchiveAddition {
    static func format(_ url: URL) -> ArchiveOutputFormat? {
        let name = url.lastPathComponent.lowercased()
        return ArchiveOutputFormat.allCases.first { name.hasSuffix("." + $0.suffix) }
    }

    private static func info(_ url: URL) throws -> stat {
        var value = stat()
        guard lstat(url.path, &value) == 0, value.st_mode & S_IFMT == S_IFREG, value.st_nlink == 1,
              access(url.path, W_OK) == 0 else { throw FileOperationSafety.failure(L10n.tr("Choose a writable archive file, not a link.")) }
        return value
    }

    /// Keep multiplicity: an archive may already contain more than one entry with the same path.
    private static func manifest(_ archive: URL, staging: URL, control: TransferControl) throws -> [String: Int] {
        let paths: [String]
        if archive.pathExtension.lowercased() == "zip" {
            // bsdtar's listing hides AppleDouble members. Inspect the central directory
            // so Finder resource forks and encrypted entries participate in the check.
            let listing = try ZipPreviewReader.read(archive, maxEntries: 100_000, maxDirectoryBytes: 32 * 1024 * 1024,
                                                    cancelled: { control.cancelled })
            guard !listing.limited else { throw FileOperationSafety.failure(L10n.tr("This archive’s file list cannot be verified.")) }
            guard !listing.entries.contains(where: \.encrypted) else {
                throw FileOperationSafety.failure(L10n.tr("Encrypted archives cannot be updated."))
            }
            paths = listing.entries.map(\.path)
        } else {
            let listing = staging.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: listing) }
            try ArchiveOperations.run("/usr/bin/tar", ["-tf", archive.path, "--passphrase", UUID().uuidString],
                                      in: staging, output: listing, control: control)
            let size = try listing.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 32 * 1024 * 1024, let text = try? String(contentsOf: listing, encoding: .utf8) else {
                throw FileOperationSafety.failure(L10n.tr("This archive’s file list cannot be verified."))
            }
            paths = text.split(separator: "\n").map(String.init)
        }
        var names: [String: Int] = [:]
        for line in paths {
            // bsdtar escapes control characters. Reject ambiguous listings instead of guessing their names.
            let parts = line.split(separator: "/").filter { $0 != "." }
            guard !line.hasPrefix("/"), !line.contains("\\"), !parts.contains("..") else {
                throw FileOperationSafety.failure(L10n.tr("This archive’s file list cannot be verified."))
            }
            if !parts.isEmpty { names[parts.joined(separator: "/"), default: 0] += 1 }
        }
        return names
    }

    private static func checkHeader(_ archive: URL, _ format: ArchiveOutputFormat) throws {
        let handle = try FileHandle(forReadingFrom: archive)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: 512) ?? Data()
        let valid: Bool
        switch format {
        case .zip: valid = header.starts(with: [80, 75, 3, 4]) || header.starts(with: [80, 75, 5, 6])
        case .sevenZip: valid = header.starts(with: [55, 122, 188, 175, 39, 28])
        case .tarGzip: valid = header.starts(with: [31, 139])
        case .tarXz: valid = header.starts(with: [253, 55, 122, 88, 90, 0])
        case .tar: valid = header.dropFirst(257).starts(with: "ustar".utf8) || (header.count == 512 && header.allSatisfy { $0 == 0 })
        }
        guard valid else { throw FileOperationSafety.failure(L10n.tr("The archive contents do not match its extension.")) }
    }

    static func run(_ selection: [URL], into archive: URL, control: TransferControl) throws {
        let fm = FileManager.default
        guard !control.cancelled else { throw CancellationError() }
        let initial = try info(archive)
        guard let format = format(archive) else { throw FileOperationSafety.failure(L10n.tr("This archive format cannot be updated.")) }
        try checkHeader(archive, format)
        let urls = FileOperationSafety.topLevel(selection)
        guard !urls.isEmpty else { throw FileOperationSafety.failure(L10n.tr("Select one or more files.")) }
        for url in urls {
            guard !FileOperationSafety.sameItem(url, archive), !FileOperationSafety.contains(url, archive) else {
                throw FileOperationSafety.failure(L10n.tr("An archive cannot contain itself or its enclosing folder."))
            }
        }
        let staging = try ArchiveOperations.stage(in: archive.deletingLastPathComponent())
        defer { try? fm.removeItem(at: staging) }
        let candidate = staging.appending(path: "Updated." + format.suffix)
        control.setName(archive.lastPathComponent)
        let old = try manifest(archive, staging: staging, control: control)
        func key(_ name: String) -> String { name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX")) }
        var occupied = Set(old.keys.compactMap { $0.split(separator: "/").first.map { key(String($0)) } })
        for url in urls {
            let name = url.lastPathComponent
            guard occupied.insert(key(name)).inserted else {
                throw FileOperationSafety.failure(L10n.tr("“\(name)” has a conflicting name. Nothing was added."))
            }
        }

        let groups = Dictionary(grouping: urls, by: { $0.deletingLastPathComponent() })
        let password = UUID().uuidString
        try ArchiveOperations.run("/usr/bin/tar", ["-xOf", archive.path, "--passphrase", password], in: staging, control: control)
        if format == .zip {
            // Keep the original ZIP members, comments and resource forks; update a copy.
            try fm.copyItem(at: archive, to: candidate)
            for (parent, members) in groups {
                try ArchiveOperations.run("/usr/bin/zip", ["-q", "-r", "-y", "-MM", "-nw", candidate.path, "--"] + members.map { "./" + $0.lastPathComponent },
                                          in: staging, cwd: parent, control: control)
            }
        } else {
            // Import the existing member stream. No temporary extraction, flattening or symlink following.
            var args = ["-cf", candidate.path] + (format.tarOptions ?? []) + ["@" + archive.path]
            for (parent, members) in groups {
                args += ["-C", parent.path] + members.map { "./" + $0.lastPathComponent }
            }
            try ArchiveOperations.run("/usr/bin/tar", args, in: staging, control: control)
        }
        let after = try manifest(candidate, staging: staging, control: control)
        guard old.allSatisfy({ after[$0.key] == $0.value }),
              urls.allSatisfy({ after[$0.lastPathComponent] != nil }) else {
            throw FileOperationSafety.failure(L10n.tr("The updated archive could not be verified. The original was kept."))
        }
        try ArchiveOperations.run("/usr/bin/tar", ["-xOf", candidate.path, "--passphrase", password], in: staging, control: control)
        // Preserve Finder tags, permission bits and ACLs on the archive itself.
        guard copyfile(archive.path, candidate.path, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_STAT | COPYFILE_XATTR)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: candidate.path)
        let latest = try info(archive)
        guard latest.st_dev == initial.st_dev, latest.st_ino == initial.st_ino, latest.st_size == initial.st_size,
              latest.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec, latest.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else {
            throw FileOperationSafety.failure(L10n.tr("The archive changed during the operation. Try again."))
        }
        guard !control.cancelled else { throw CancellationError() }
        guard Darwin.rename(candidate.path, archive.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
