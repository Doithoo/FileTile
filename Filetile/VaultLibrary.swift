import AppKit
import Observation
import UniformTypeIdentifiers

nonisolated struct VaultEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let image: URL
    var name: String { image.deletingPathExtension().lastPathComponent }
    // Stable on-disk mount location for vaults created before the spelling change.
    var mount: URL { URL(fileURLWithPath: "/Volumes/FileTileVault-" + id.uuidString) }
}

struct VaultPrompt: Identifiable {
    let id = UUID()
    let entry: VaultEntry
    let create: Bool
    let pane: PaneModel
}

@Observable final class VaultLibrary {
    static let shared = VaultLibrary()
    private let key = "vaults.v1"
    private(set) var entries: [VaultEntry]
    private(set) var mounted: [UUID: [URL]] = [:] // An attached but unmounted device still needs locking.
    private(set) var verified = false
    private(set) var busy = false
    private var revision = 0
    private var appliedRevision = 0
    private var pendingAutoLock = false
    private var observers: [NSObjectProtocol] = []

    private init() {
        entries = UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([VaultEntry].self, from: $0) } ?? []
        let work = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            observers.append(work.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.refresh() }
            })
        }
        observers.append(DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.lockAll() }
        })
        Task { await refresh() }
    }

    func find(_ image: URL) -> VaultEntry {
        let canonical = image.resolvingSymlinksInPath().standardizedFileURL
        return entries.first { $0.image.path == canonical.path } ?? VaultEntry(id: UUID(), image: canonical)
    }

    func owner(of url: URL) -> VaultEntry? {
        guard url.isFileURL, !entries.isEmpty else { return nil }
        let path = url.standardizedFileURL.path
        func lookup(_ path: String) -> VaultEntry? {
            entries.first { entry in
                ([entry.mount] + (mounted[entry.id] ?? [])).contains { root in
                    path.compare(root.path, options: .caseInsensitive) == .orderedSame
                        || path.range(of: root.path + "/", options: [.anchored, .caseInsensitive]) != nil
                }
            }
        }
        if let entry = lookup(path) { return entry }
        // Resolve aliases only when there is an open vault.
        return mounted.isEmpty ? nil : lookup(url.resolvingSymlinksInPath().standardizedFileURL.path)
    }

    // For writes, follow the destination's real mount, never a symlink merely located inside a vault.
    func mountedOwner(of url: URL) -> VaultEntry? {
        guard verified, !mounted.isEmpty else { return nil }
        let actual = url.resolvingSymlinksInPath().standardizedFileURL
        guard let device = FileDrop.device(actual, followLink: true) else { return nil }
        return entries.first { entry in
            (mounted[entry.id] ?? []).contains { root in
                FileOperationSafety.contains(root, actual) && FileDrop.device(root, followLink: true) == device
            }
        }
    }

    func forget(_ entry: VaultEntry) {
        guard verified, !busy, mounted[entry.id] == nil else { return }
        entries.removeAll { $0.id == entry.id }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: key) }
    }

    func refresh() async {
        guard !entries.isEmpty else { return }
        revision += 1
        let generation = revision
        do {
            let attachments = try await Task.detached { try VaultDisk.attached() }.value
            guard generation >= appliedRevision else { return }
            appliedRevision = generation
            var result: [UUID: [URL]] = [:]
            for entry in entries {
                let matches = VaultDisk.matches(attachments, entry.image)
                guard matches.allSatisfy(\.encrypted) else {
                    verified = false
                    return
                }
                if !matches.isEmpty { result[entry.id] = matches.flatMap(\.roots) }
                else if attachments.flatMap(\.roots).contains(where: { root in
                    ([entry.mount] + (mounted[entry.id] ?? [])).contains(where: { $0.path == root.path })
                }) {
                    // A renamed backing image or reused mount point is ambiguous. Never detach an unrelated device.
                    verified = false
                    return
                }
            }
            for (id, roots) in mounted {
                for root in roots where !(result[id] ?? []).contains(root) { AppModel.leaveVault(root) }
            }
            mounted = result
            verified = true
        } catch {
            if generation >= appliedRevision { appliedRevision = generation; verified = false } // Unknown is never reported as locked.
        }
    }

    func open(_ prompt: VaultPrompt, password: String, gigabytes: Int) async throws {
        guard !busy else { throw FileOperationSafety.failure(L10n.tr("Another vault operation is running.")) }
        busy = true
        defer { finish() }
        let entry = entries.first { $0.image.path == prompt.entry.image.path } ?? prompt.entry
        guard owner(of: entry.image) == nil else { throw FileOperationSafety.failure(L10n.tr("Choose a location outside another vault.")) }
        if prompt.create {
            try await Task.detached { try VaultDisk.create(entry.image, password: password, gigabytes: gigabytes) }.value
        }
        try await Task.detached { try VaultDisk.requireEncryption(entry.image) }.value
        if !entries.contains(entry) { entries.append(entry); save() }
        do {
            let root = try await Task.detached { try VaultDisk.unlock(entry.image, at: entry.mount, password: password) }.value
            await refresh()
            guard verified, mounted[entry.id]?.contains(where: { $0.path == root.path }) == true else {
                throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
            }
            if !pendingAutoLock { prompt.pane.navigate(to: root) }
        } catch { await refresh(); throw error }
    }

    func lock(_ entry: VaultEntry) async throws {
        guard !busy, !AppModel.hasActiveFileOperations else {
            throw FileOperationSafety.failure(L10n.tr("The vault has not been locked. Wait for file operations to finish, then try again."))
        }
        busy = true
        defer { finish() }
        let roots = mounted[entry.id] ?? [entry.mount]
        for root in roots { AppModel.prepareVaultLock(root) }
        do {
            try await Task.detached { try VaultDisk.lock(entry.image) }.value
            await refresh()
            guard verified, mounted[entry.id] == nil else {
                throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
            }
        } catch { await refresh(); throw error }
    }

    private func finish() {
        busy = false
        if pendingAutoLock {
            pendingAutoLock = false
            Task { await lockAll() }
        }
    }

    @discardableResult func lockAll() async -> Bool {
        if busy { pendingAutoLock = true; return false }
        guard !entries.isEmpty else { return true }
        await refresh()
        var success = true
        for entry in entries where !verified || mounted[entry.id] != nil {
            do { try await lock(entry) }
            catch { AppModel.reportVaultError(error.localizedDescription); success = false }
        }
        return success && verified && mounted.isEmpty
    }
}

extension AppModel {
    func chooseVault(create: Bool) {
        let panel: NSSavePanel
        if create {
            panel = NSSavePanel()
            panel.nameFieldStringValue = L10n.tr("Private Files") + ".sparsebundle"
            panel.canCreateDirectories = true
        } else {
            let open = NSOpenPanel()
            open.canChooseFiles = true
            open.canChooseDirectories = false
            open.treatsFilePackagesAsDirectories = false
            panel = open
        }
        panel.allowedContentTypes = [.init(filenameExtension: "sparsebundle") ?? .package]
        panel.title = create ? L10n.tr("New Vault…") : L10n.tr("Open Vault…")
        guard panel.runModal() == .OK, let image = panel.url else { return }
        showVault(VaultLibrary.shared.find(image), create: create)
    }

    func showVault(_ entry: VaultEntry, create: Bool = false) {
        if !create, VaultLibrary.shared.verified, let root = VaultLibrary.shared.mounted[entry.id]?.first,
           FileManager.default.fileExists(atPath: root.path) { active.navigate(to: root); return }
        vaultPrompt = VaultPrompt(entry: entry, create: create, pane: active)
    }

    func lockVault(_ entry: VaultEntry) {
        Task {
            do { try await VaultLibrary.shared.lock(entry) }
            catch { alert = error.localizedDescription }
        }
    }
}
