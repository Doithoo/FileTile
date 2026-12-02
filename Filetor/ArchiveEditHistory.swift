import Foundation
import Darwin
import CryptoKit

/// A precise version for the reviewed listing, the verified writer and history.
nonisolated struct ArchiveStamp: Equatable, Sendable {
    let device: dev_t, inode: ino_t, size: off_t
    let seconds: Int, nanoseconds: Int
    private let digest: Data?
    init(_ url: URL) throws {
        let s = try ArchiveAddition.info(url)
        device = s.st_dev; inode = s.st_ino; size = s.st_size
        seconds = s.st_ctimespec.tv_sec; nanoseconds = s.st_ctimespec.tv_nsec
        // FAT and some network volumes do not expose a reliable change time.
        // A same-length in-place overwrite must still invalidate the undo step.
        var volume = statfs()
        guard statfs(url.path, &volume) == 0 else { throw ArchiveStamp.stale }
        let kind = withUnsafeBytes(of: &volume.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        if kind == "apfs" { digest = nil } else {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            var hash = SHA256()
            while let data = try file.read(upToCount: 1 << 20), !data.isEmpty { hash.update(data: data) }
            digest = Data(hash.finalize())
        }
    }
    static var stale: NSError { FileOperationSafety.failure(L10n.tr("The archive changed during the operation. Try again.")) }
}

/// The inactive file lives in a private, system-managed replacement directory on
/// the same volume. History owns it; discarding the step releases the snapshot.
nonisolated final class ArchiveEditHistory: @unchecked Sendable {
    private final class Revision {
        var stamp: ArchiveStamp
        init(_ stamp: ArchiveStamp) { self.stamp = stamp }
    }
    // Adjacent edits share revision objects. Swapping an inode changes its ctime;
    // acknowledge only swaps performed here, never edits by another application.
    private static let lock = NSLock()
    private static let revisions = NSMapTable<NSString, Revision>.strongToWeakObjects()
    private static func revision(_ stamp: ArchiveStamp) -> Revision {
        let key = "\(stamp.device):\(stamp.inode)" as NSString
        if let existing = revisions.object(forKey: key), existing.stamp == stamp { return existing }
        let next = Revision(stamp)
        revisions.setObject(next, forKey: key)
        return next
    }

    private let archive: URL, directory: URL
    private var slot: URL
    private var active: Revision, inactive: Revision
    private var canExchange = true
    private init(_ archive: URL, _ directory: URL, _ slot: URL, _ active: Revision, _ inactive: Revision) {
        self.archive = archive; self.directory = directory; self.slot = slot
        self.active = active; self.inactive = inactive
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    static func install(_ candidate: URL, at archive: URL, expected: ArchiveStamp, control: TransferControl) throws -> ArchiveEditHistory {
        let fm = FileManager.default
        let directory = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: archive, create: true)
        do {
            let slot = directory.appending(path: "archive-version")
            try fm.moveItem(at: candidate, to: slot)
            let receipt = try lock.withLock {
                try ArchiveEditHistory(archive, directory, slot, revision(expected), revision(ArchiveStamp(slot)))
            }
            try receipt.exchange(control)
            return receipt
        } catch { try? fm.removeItem(at: directory); throw error }
    }

    private func exchange(_ control: TransferControl?) throws {
        var coordinationError: NSError?
        var outcome: Swift.Result<Void, Error>?
        NSFileCoordinator().coordinate(writingItemAt: archive, options: .forReplacing, error: &coordinationError) { target in
            outcome = Swift.Result {
                try Self.lock.withLock {
                    guard canExchange, try ArchiveStamp(target) == active.stamp, try ArchiveStamp(slot) == inactive.stamp else { throw ArchiveStamp.stale }
                    if control?.cancelled == true { throw CancellationError() }
                    // Some removable volumes support atomic replacement but not exchange.
                    // On those, keep a copy first, then publish with one same-volume rename.
                    if renamex_np(target.path, slot.path, UInt32(RENAME_SWAP)) != 0 {
                        let code = errno
                        guard [ENOTSUP, ENOSYS, EINVAL].contains(code) else {
                            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
                        }
                        let backup = directory.appending(path: UUID().uuidString)
                        do {
                            try FileManager.default.copyItem(at: target, to: backup)
                            guard try ArchiveStamp(target) == active.stamp else { throw ArchiveStamp.stale }
                            if control?.cancelled == true { throw CancellationError() }
                            guard rename(slot.path, target.path) == 0 else {
                                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                            }
                        } catch { try? FileManager.default.removeItem(at: backup); throw error }
                        slot = backup
                    }
                    swap(&active, &inactive)
                    // Publication has already succeeded. If a volume disappears here,
                    // retain the backup and refuse further history writes for this edit.
                    guard let published = try? ArchiveStamp(target), let saved = try? ArchiveStamp(slot) else {
                        canExchange = false
                        return
                    }
                    active.stamp = published
                    inactive.stamp = saved
                    for version in [active, inactive] {
                        let key = "\(version.stamp.device):\(version.stamp.inode)" as NSString
                        Self.revisions.setObject(version, forKey: key)
                    }
                }
            }
        }
        if let outcome { return try outcome.get() }
        throw coordinationError ?? ArchiveStamp.stale
    }

    func toggle() async -> String? {
        await Task.detached(priority: .userInitiated) {
            do { try self.exchange(nil); return nil as String? }
            catch { return error.localizedDescription }
        }.value
    }
}
