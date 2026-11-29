import Foundation
import Darwin
import SwiftUI

/// Capture only the items shown in the confirmation, including hidden items.
/// Never remove the Trash directory itself or follow a top-level symbolic link.
nonisolated struct TrashDeletion {
    nonisolated struct Identity: Equatable {
        let device: dev_t
        let inode: ino_t
        let mode: mode_t
        nonisolated init(_ url: URL) throws {
            var value = stat()
            guard lstat(url.path, &value) == 0 else {
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
            device = value.st_dev; inode = value.st_ino; mode = value.st_mode
        }
        nonisolated var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    }
    struct Item {
        let url: URL
        let identity: Identity
        let root: URL
        let rootIdentity: Identity
    }
    let items: [Item]
    let emptying: Bool

    nonisolated static func capture(selection: Set<URL>?) throws -> TrashDeletion {
        let roots = TrashLocation.mountedRoots()
        guard roots.allSatisfy(TrashLocation.isRoot) else {
            throw FileOperationSafety.failure(L10n.tr("This location is not a supported Trash folder."))
        }
        return try snapshot(roots: roots, selection: selection)
    }

    /// Snapshot all participating roots before showing a single confirmation.
    /// An unused volume may have no Trash yet. Other preflight errors abort the batch.
    nonisolated static func snapshot(roots: [URL], selection: Set<URL>? = nil) throws -> TrashDeletion {
        var items: [Item] = [], seen = Set<String>()
        var remaining = selection ?? []
        for candidate in roots {
            let root = candidate.standardizedFileURL
            guard seen.insert(root.path).inserted else { continue }
            let subset = selection?.filter { $0.standardizedFileURL.path.hasPrefix(root.path + "/") }
            if subset?.isEmpty == true { continue }
            do {
                let identity: Identity
                do { identity = try Identity(root) }
                catch let error as NSError where selection == nil && error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
                    continue
                }
                items += try snapshot(root: root, identity: identity, selection: subset).items
                if let subset { remaining.subtract(subset) }
            } catch {
                throw FileOperationSafety.failure("\(TrashLocation.diskName(root)): \(error.localizedDescription)")
            }
        }
        guard remaining.isEmpty else {
            throw FileOperationSafety.failure(L10n.tr("The selection is outside Trash or passes through a symbolic link."))
        }
        return TrashDeletion(items: items, emptying: selection == nil)
    }

    /// Internal engine accepts a fixture root so tests never touch real Trash.
    nonisolated static func snapshot(root: URL, selection: Set<URL>? = nil) throws -> TrashDeletion {
        return try snapshot(root: root.standardizedFileURL, identity: Identity(root), selection: selection)
    }

    private nonisolated static func snapshot(root: URL, identity: Identity, selection: Set<URL>?) throws -> TrashDeletion {
        guard identity.isDirectory, root.resolvingSymlinksInPath().path == root.path else {
            throw FileOperationSafety.failure(L10n.tr("Trash was redirected. Nothing was deleted."))
        }
        let urls = try selection.map { FileOperationSafety.topLevel(Array($0)) }
            ?? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        let items = try urls.sorted { $0.path < $1.path }.map { url -> Item in
            let url = url.standardizedFileURL
            guard url.path != root.path, url.path.hasPrefix(root.path + "/"),
                  url.deletingLastPathComponent().resolvingSymlinksInPath().path == url.deletingLastPathComponent().path else {
                throw FileOperationSafety.failure(L10n.tr("The selection is outside Trash or passes through a symbolic link."))
            }
            return Item(url: url, identity: try Identity(url), root: root, rootIdentity: identity)
        }
        return TrashDeletion(items: items, emptying: selection == nil)
    }

    nonisolated func remove(_ item: Item) throws {
        let root = item.root
        guard try Identity(root) == item.rootIdentity,
              root.resolvingSymlinksInPath().path == root.path,
              item.url.path != root.path, item.url.path.hasPrefix(root.path + "/"),
              item.url.deletingLastPathComponent().resolvingSymlinksInPath().path == item.url.deletingLastPathComponent().path,
              try Identity(item.url) == item.identity else {
            throw FileOperationSafety.failure(L10n.tr("The item or Trash folder changed after confirmation; skipped."))
        }
        try FileManager.default.removeItem(at: item.url)
    }

    var title: String { emptying ? L10n.tr("Empty Trash?") : L10n.tr("Delete Selected Items Immediately?") }
    var message: String {
        if emptying {
            return L10n.tr("Permanently delete all \(items.count) items in Trash on this Mac and connected disks, including hidden items and folder contents? This cannot be undone.")
        }
        return L10n.tr("Permanently delete the \(items.count) selected items and their contents? This cannot be undone.")
    }
}

extension AppModel {
    func requestTrashDeletion(selection: Set<URL>? = nil) {
        guard !preparingTrashDeletion, trashDeletionJob == nil, pendingTrashDeletion == nil else { return }
        preparingTrashDeletion = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try TrashDeletion.capture(selection: selection) }
            }.value
            preparingTrashDeletion = false
            switch result {
            case .success(let snapshot):
                if snapshot.items.isEmpty { alert = L10n.tr("Trash is already empty.") }
                else { pendingTrashDeletion = snapshot }
            case .failure(let error): alert = L10n.tr("Cannot prepare Trash deletion: \(error.localizedDescription)")
            }
        }
    }

    func confirmTrashDeletion() {
        guard let snapshot = pendingTrashDeletion else { return }
        pendingTrashDeletion = nil
        let job = TransferJob(title: snapshot.emptying ? L10n.tr("Emptying Trash") : L10n.tr("Deleting selected Trash items"))
        trashDeletionJob = job
        transfers.jobs.append(job)
        Task {
            job.currentName = L10n.tr("Waiting for other file operations…")
            let acquired = await TransferScheduler.shared.acquire(job.id)
            var failures: [String] = []
            var deleted = 0
            if acquired {
                for (index, item) in snapshot.items.enumerated() {
                    if job.control.cancelled { break }
                    job.currentName = item.url.lastPathComponent
                    let result = await Task.detached(priority: .userInitiated) {
                        Result { try snapshot.remove(item) }
                    }.value
                    switch result {
                    case .success: deleted += 1
                    case .failure(let error): failures.append("\(TrashLocation.diskName(item.root)) / \(item.url.lastPathComponent): \(error.localizedDescription)")
                    }
                    job.fraction = Double(index + 1) / Double(snapshot.items.count)
                }
                TransferScheduler.shared.release(job.id)
            }
            job.isFinished = true
            job.currentName = job.control.cancelled ? L10n.tr("Stopped") : (failures.isEmpty ? L10n.tr("Completed") : L10n.tr("Completed with errors"))
            if snapshot.emptying, deleted > 0, failures.isEmpty, !job.control.cancelled {
                playTrashSound(.emptyTrash)
            }
            trashDeletionJob = nil
            refresh()
            if !failures.isEmpty || job.control.cancelled {
                alert = L10n.tr("Deleted \(deleted) of \(snapshot.items.count) top-level items. ")
                    + (job.control.cancelled ? L10n.tr("Stopped; completed deletions cannot be undone.\n") : L10n.tr("Some items could not be fully deleted.\n"))
                    + failures.joined(separator: "\n")
            }
            try? await Task.sleep(for: .seconds(1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }
}

struct EmptyTrashButton: View {
    let app: AppModel
    var body: some View {
        Button(L10n.tr("Empty Trash…")) { app.requestTrashDeletion() }
            .disabled(app.preparingTrashDeletion || app.trashDeletionJob != nil || app.pendingTrashDeletion != nil)
            .accessibilityIdentifier("empty-unified-trash")
    }
}
