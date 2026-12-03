import Foundation
import Darwin

/// Portable 7z files, with encrypted data and headers. Passwords never enter argv or the environment.
nonisolated enum EncryptedCopy {
    typealias Failure = FileOperationSafety
    static var helper: URL {
        let resources = Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.resourceURL! : Bundle.main.bundleURL.appending(path: "Resources")
        return resources.appending(path: "SevenZip.bundle/Contents/MacOS/7zz")
    }

    /// Inspect only the bounded encoded-header descriptor, not the packed file data.
    static func protectedHeader(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "7z", let file = try? PreviewFile(url),
              let start = try? file.read(at: 0, count: 32), start.count == 32, start.starts(with: [55,122,188,175,39,28]) else { return false }
        func number(_ i: Int) -> UInt64 { (0..<8).reduce(0) { $0 | UInt64(start[i+$1]) << (8*$1) } }
        let offset = number(12), length = number(20)
        guard offset <= file.size - 32, length <= file.size - 32 - offset, length > 6, length <= 65536,
              let header = try? file.read(at: 32 + offset, count: Int(length)), header.first == 0x17 else { return false }
        return header.range(of: Data([0x06, 0xf1, 0x07, 0x01])) != nil // 7zAES coder ID
    }

    static func validPassword(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 512 && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    struct Stamp: Equatable, Sendable {
        let device: dev_t, inode: ino_t, size: off_t, seconds: Int, nanos: Int
        init(_ url: URL) throws {
            var s = stat()
            guard lstat(url.path, &s) == 0 else { throw POSIXError(.ENOENT) }
            device = s.st_dev; inode = s.st_ino; size = s.st_size; seconds = s.st_ctimespec.tv_sec; nanos = s.st_ctimespec.tv_nsec
        }
    }

    struct Receipt: Sendable {
        let archive: URL, sources: [URL], archiveStamp: Stamp, sourceStamps: [URL: Stamp]
        func checkOriginals(control: TransferControl) throws {
            // A portable 7z does not preserve resource forks. Never suggest disposing of those originals.
            for url in sourceStamps.keys {
                if control.cancelled { throw CancellationError() }
                let bytes = getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, XATTR_NOFOLLOW)
                if bytes > 0 || (bytes < 0 && errno != ENOATTR && errno != ENOTSUP) {
                    throw Failure.failure(L10n.tr("This selection includes Mac resource forks. Keep the originals or use a vault to preserve them."))
                }
            }
            guard try Stamp(archive) == archiveStamp, try inventory(sources, control: control) == sourceStamps else {
                throw Failure.failure(L10n.tr("The archive or originals changed. The originals were kept."))
            }
        }
    }

    private static func inventory(_ roots: [URL], control: TransferControl) throws -> [URL: Stamp] {
        let fm = FileManager.default
        var pending = roots, result: [URL: Stamp] = [:]
        while let url = pending.popLast() {
            if control.cancelled { throw CancellationError() }
            let kind = try fm.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard kind == .typeRegular || kind == .typeDirectory else {
                throw Failure.failure(L10n.tr("Only regular files and folders are supported. Remove symbolic links and special files from the selection."))
            }
            result[url] = try Stamp(url)
            if kind == .typeDirectory {
                pending += try fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
            }
        }
        return result
    }

    private static func command(_ args: [String], password: String, cwd: URL, writable: URL, control: TransferControl) throws {
        guard validPassword(password) else { throw Failure.failure(L10n.tr("Enter a password without line breaks or control characters (up to 512 UTF-8 bytes).")) }
        if control.cancelled { throw CancellationError() }
        let process = Process(), input = Pipe()
        let profile = #"(version 1)(allow default)(deny network*)(deny file-write*)(allow file-write* (subpath (param "DEST")))"#
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        // Foundation shortens /private/var to /var; Seatbelt matches the actual VFS path.
        guard let physical = realpath(writable.path, nil) else { throw POSIXError(.ENOENT) }
        defer { free(physical) }
        process.arguments = ["-D", "DEST=" + String(cString: physical), "-p", profile, helper.path] + args
        process.environment = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]
        process.currentDirectoryURL = cwd
        process.standardInput = input.fileHandleForReading
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try input.fileHandleForWriting.write(contentsOf: Data((password + "\n" + password + "\n").utf8))
        try input.fileHandleForWriting.close()
        try process.run()
        var stopped: Date?
        while process.isRunning {
            if control.cancelled {
                if stopped == nil { process.terminate(); stopped = Date() }
                else if Date().timeIntervalSince(stopped!) > 2 { kill(process.processIdentifier, SIGKILL) }
            }
            Thread.sleep(forTimeInterval: 0.04)
        }
        process.waitUntilExit()
        if control.cancelled { throw CancellationError() }
        guard process.terminationStatus == 0 else {
            throw Failure.failure(args.first == "a" ? L10n.tr("Could not create the encrypted copy. Check access and free space.")
                                  : L10n.tr("Could not decrypt and verify the archive. Check the password, archive and available space."))
        }
    }

    static func create(_ selection: [URL], in directory: URL, name: String, password: String, control: TransferControl) throws -> Receipt {
        let fm = FileManager.default, sources = Failure.topLevel(selection)
        guard !sources.isEmpty, Failure.validName(name), name.lowercased().hasSuffix(".7z"), name.count > 3 else {
            throw Failure.failure(L10n.tr("Enter a valid name for the .7z file."))
        }
        guard !sources.contains(where: { Failure.contains($0, directory) }) else {
            throw Failure.failure(L10n.tr("Choose an output folder outside the folders being compressed."))
        }
        let names = sources.map { $0.lastPathComponent.folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping }
        guard Set(names).count == sources.count else { throw Failure.failure(L10n.tr("Selected items have the same name. Rename them or create separate copies.")) }
        let before = try inventory(sources, control: control)
        let stage = try ArchiveOperations.stage(in: directory)
        defer { try? fm.removeItem(at: stage) }
        let packed = stage.appending(path: "Encrypted.7z")
        for (parent, group) in Dictionary(grouping: sources, by: { $0.deletingLastPathComponent() }) {
            // Relative operands include no parent directories, even for selections from different panes.
            try command(["a", "-t7z", "-mhe=on", "-p", "-mx=3", "-mmt=2", "-snl", "-spd", "--", packed.path] +
                        group.map { "./" + $0.lastPathComponent }, password: password, cwd: parent, writable: stage, control: control)
        }
        guard protectedHeader(packed) else { throw Failure.failure(L10n.tr("File name encryption could not be verified.")) }
        try command(["t", "-t7z", "-mmt=2", "--", packed.path], password: password, cwd: stage, writable: stage, control: control)
        guard try inventory(sources, control: control) == before else { throw Failure.failure(L10n.tr("The archive or originals changed. The originals were kept.")) }
        let final = FileTools.unique(directory.appending(path: name), preservingExtension: "7z")
        try publish(packed, to: final, control: control)
        return Receipt(archive: final, sources: sources, archiveStamp: try Stamp(final), sourceStamps: before)
    }

    private static func publish(_ staged: URL, to url: URL, control: TransferControl) throws {
        if control.cancelled { throw CancellationError() }
        guard renamex_np(staged.path, url.path, UInt32(RENAME_EXCL)) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }

    private static func quarantineData(_ url: URL) throws -> Data? {
        let key = "com.apple.quarantine"
        let count = getxattr(url.path, key, nil, 0, 0, XATTR_NOFOLLOW)
        if count < 0, errno == ENOATTR || errno == ENOTSUP { return nil }
        guard count >= 0, count <= 65536 else { throw POSIXError(.EIO) }
        var data = Data(count: count)
        guard data.withUnsafeMutableBytes({ getxattr(url.path, key, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == count else { throw POSIXError(.EIO) }
        return data
    }

    static func decrypt(_ archive: URL, in directory: URL, password: String, control: TransferControl) throws -> [URL] {
        let fm = FileManager.default, stage = try ArchiveOperations.stage(in: directory)
        defer { try? fm.removeItem(at: stage) }
        try command(["x", "-t7z", "-mmt=2", "-aou", "-y", "--", archive.path], password: password, cwd: stage, writable: stage, control: control)
        let items = try fm.contentsOfDirectory(at: stage, includingPropertiesForKeys: nil)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !items.isEmpty else { throw Failure.failure(L10n.tr("The archive contains no files or folders.")) }
        let entries = try inventory(items, control: control) // Do not publish links from an untrusted archive.
        let quarantine = try quarantineData(archive)
        for path in entries.keys {
            if control.cancelled { throw CancellationError() }
            var st = stat()
            guard lstat(path.path, &st) == 0, (st.st_mode & S_IFMT) != S_IFREG || st.st_nlink == 1 else {
                throw Failure.failure(L10n.tr("This archive contains unsupported linked items."))
            }
            if let quarantine {
                // An executable extracted from a downloaded archive must retain macOS quarantine.
                guard quarantine.withUnsafeBytes({ setxattr(path.path, "com.apple.quarantine", $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW) }) == 0 else {
                    throw Failure.failure(L10n.tr("Could not preserve the downloaded archive’s quarantine information."))
                }
            }
        }
        var published: [URL] = []
        do {
            for item in items {
                let target = FileTools.unique(directory.appending(path: item.lastPathComponent))
                try publish(item, to: target, control: control)
                published.append(target)
            }
        } catch {
            // Never delete a result a user might already have opened or changed.
            if !published.isEmpty { throw Failure.failure(L10n.tr("Some decrypted items were saved before the operation stopped:") + "\n" + published.map(\.path).joined(separator: "\n")) }
            throw error
        }
        return published
    }
}
