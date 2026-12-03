import SwiftUI
import UniformTypeIdentifiers

/// Shared action availability and labels for AppKit and SwiftUI context menus.
enum ArchiveMenuAction: String, CaseIterable, Identifiable {
    case compress, encrypt, decrypt, extract, manage
    var id: String { rawValue }
    var title: String {
        switch self {
        case .encrypt: return L10n.tr("Create Encrypted Copy…")
        case .decrypt: return L10n.tr("Decrypt Archive…")
        case .manage: return L10n.tr("Manage Archive Contents…")
        case .compress: return L10n.tr("Compress To")
        case .extract: return L10n.tr("Extract")
        }
    }
    var help: String {
        switch self {
        case .encrypt: return L10n.tr("Create a password-protected 7z copy and keep the originals.")
        case .decrypt: return L10n.tr("Open with a password and save the decrypted files.")
        case .manage: return L10n.tr("Browse the archive and remove selected items.")
        case .compress: return L10n.tr("Create an archive beside the selected items.")
        case .extract: return L10n.tr("Extract the contents beside each archive or into a folder you choose.")
        }
    }
    static func available(for urls: Set<URL>) -> [Self] {
        guard !urls.isEmpty else { return [] }
        if urls.count == 1, let url = urls.first, EncryptedCopy.protectedHeader(url) { return [.decrypt] }
        var actions: [Self] = [.compress, .encrypt]
        if urls.allSatisfy(FileTools.isArchive) { actions.append(.extract) }
        if urls.count == 1, let archive = urls.first, ArchiveAddition.format(archive) != nil,
           (try? ArchiveAddition.info(archive)) != nil { actions.append(.manage) }
        return actions
    }
}

struct CompressionFormatMenu: View {
    let perform: (ArchiveOutputFormat) -> Void
    var body: some View {
        Menu(ArchiveMenuAction.compress.title) {
            ForEach(ArchiveOutputFormat.allCases, id: \.self) { format in
                Button(format.rawValue) { perform(format) }
            }
        }.help(ArchiveMenuAction.compress.help)
    }
}

enum ArchiveExtractionChoice: CaseIterable {
    case here, folder
    var title: String {
        switch self {
        case .here: L10n.tr("Extract Here")
        case .folder: L10n.tr("Extract to Folder…")
        }
    }
    var symbol: String { self == .here ? "arrow.down.to.line" : "folder" }
}

struct ExtractionMenu: View {
    let perform: (ArchiveExtractionChoice) -> Void
    var body: some View {
        Menu(ArchiveMenuAction.extract.title) {
            ForEach(ArchiveExtractionChoice.allCases, id: \.self) { choice in
                Button { perform(choice) } label: { Label(choice.title, systemImage: choice.symbol) }
            }
        }.help(ArchiveMenuAction.extract.help)
    }
}

struct ArchiveContextActions: View {
    let urls: Set<URL>
    let app: AppModel
    let pane: PaneModel
    var body: some View {
        ForEach(ArchiveMenuAction.available(for: urls)) { action in
            switch action {
            case .compress:
                CompressionFormatMenu { format in app.activate(pane); app.compress(urls, as: format) }
            case .encrypt, .decrypt:
                Button(action.title) { app.encryptionDialog(urls, in: pane, decrypt: action == .decrypt) }.help(action.help)
            case .manage:
                Button(action.title) { app.activate(pane); app.managedArchive = urls.first }.help(action.help)
            case .extract:
                ExtractionMenu { choice in app.activate(pane); app.decompress(urls, choice: choice) }
            }
        }
    }
}

struct OpenWithContextMenu: View {
    let urls: Set<URL>
    let app: AppModel
    var body: some View {
        let applications = app.openApps(for: urls)
        Menu(L10n.tr("Open With")) {
            ForEach(applications, id: \.self) { url in
                Button(FileManager.default.displayName(atPath: url.path)) { app.open(urls, with: url) }
            }
            if !applications.isEmpty { Divider() }
            Button(L10n.tr("Other…")) { app.chooseApplication(for: urls) }
        }
    }
}

extension AppModel {
    func chooseApplication(for urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = L10n.tr("Open")
        panel.message = L10n.tr("Choose an application to open the selected files.")
        guard panel.runModal() == .OK, let application = panel.url else { return }
        open(urls, with: application)
    }

    func compress(_ urls: Set<URL>, as format: ArchiveOutputFormat = .zip) {
        guard !urls.isEmpty else { return }
        guard let directory = ArchiveOperations.destination(for: urls, choose: {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.allowsMultipleSelection = false
            if active.currentURL.isFileURL { panel.directoryURL = active.currentURL }
            panel.message = L10n.tr("The selected items are in different folders. Choose where to save the archive.")
            return panel.runModal() == .OK ? panel.url : nil
        }) else { return }
        startArchiveOperation(urls, operation: .compress(format, directory))
    }

    func decompress(_ urls: Set<URL>, choice: ArchiveExtractionChoice = .here,
                    chooseFolder: (URL) -> URL? = AppModel.chooseExtractionFolder) {
        guard let first = urls.min(by: { $0.path < $1.path }) else { return }
        let directory: URL?
        switch choice {
        case .here: directory = nil // Resolve each archive's own parent, including in virtual panes.
        case .folder:
            guard let chosen = chooseFolder(first.deletingLastPathComponent()) else { return }
            directory = chosen
        }
        if urls.contains(where: EncryptedCopy.protectedHeader) {
            guard urls.count == 1 else { alert = L10n.tr("Open one encrypted archive at a time."); return }
            encryptionDialog(urls, in: active, decrypt: true, destination: directory)
            return
        }
        startArchiveOperation(urls, operation: .extract(directory))
    }

    private static func chooseExtractionFolder(_ initial: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = initial
        panel.prompt = L10n.tr("Extract")
        return panel.runModal() == .OK ? panel.url : nil
    }

    func addFiles(_ urls: [URL], toArchive archive: URL, in pane: PaneModel) {
        startArchiveOperation(Set(urls), operation: .add(archive), in: pane)
    }

    func removeArchiveMembers(_ selection: Set<String>, from archive: URL, reviewed: ArchiveStamp) async throws {
        let job = TransferJob(title: L10n.tr("Removing items from \(archive.lastPathComponent)"))
        job.indeterminate = true
        transfers.jobs.append(job)
        defer { transfers.jobs.removeAll { $0.id == job.id } }
        guard await TransferScheduler.shared.acquire(job.id) else { throw CancellationError() }
        defer { TransferScheduler.shared.release(job.id) }
        let history = try await Task.detached(priority: .userInitiated) {
            try ArchiveContents.remove(selection, from: archive, reviewed: reviewed, control: job.control)
        }.value
        pushUndo(L10n.tr("Remove \(selection.count) from \(archive.lastPathComponent)"), paths: [archive], undo: { await history.toggle() }, redo: { await history.toggle() })
        refresh()
    }

    private enum Operation {
        case compress(ArchiveOutputFormat, URL), extract(URL?), add(URL)
    }

    private func startArchiveOperation(_ urls: Set<URL>, operation: Operation, in origin: PaneModel? = nil) {
        guard !urls.isEmpty else { return }
        let pane = origin ?? active
        let list = urls.sorted { $0.path < $1.path }
        let title: String
        switch operation {
        case .add(let archive): title = L10n.tr("Adding to \(archive.lastPathComponent)")
        case .extract: title = L10n.tr("Extracting \(list.count) archive(s)")
        case .compress(let format, _): title = L10n.tr("Compressing to \(format.rawValue)")
        }
        let job = TransferJob(title: title)
        job.indeterminate = true
        transfers.jobs.append(job)
        Task {
            job.currentName = L10n.tr("Waiting for other file operations…")
            let acquired = await TransferScheduler.shared.acquire(job.id)
            guard acquired, !job.control.cancelled else {
                if acquired { TransferScheduler.shared.release(job.id) }
                transfers.jobs.removeAll { $0.id == job.id }
                return
            }
            let poller = Task {
                while !Task.isCancelled {
                    job.currentName = job.control.snapshot.name
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                switch operation {
                case .add(let archive):
                    do {
                        let history = try ArchiveAddition.run(list, into: archive, control: job.control)
                        return ArchiveOperations.Result(outputs: [archive], history: history)
                    } catch is CancellationError { return ArchiveOperations.Result(cancelled: true) }
                    catch { return ArchiveOperations.Result(failures: [error.localizedDescription]) }
                case .extract(let directory): return ArchiveOperations.extract(list, in: directory, control: job.control)
                case .compress(let format, let directory):
                    return ArchiveOperations.compress(list, in: directory, format: format, control: job.control)
                }
            }.value
            poller.cancel()
            TransferScheduler.shared.release(job.id)
            job.indeterminate = false
            job.fraction = 1
            job.isFinished = true
            job.currentName = result.cancelled ? L10n.tr("Cancelled; completed results were kept") : (result.failures.isEmpty ? L10n.tr("Completed") : L10n.tr("Completed with errors"))
            if case .add(let archive) = operation, let history = result.history {
                let count = FileOperationSafety.topLevel(list).count
                pushUndo(L10n.tr("Add \(count) to \(archive.lastPathComponent)"), paths: [archive], undo: { await history.toggle() }, redo: { await history.toggle() })
                transfers.playTransferSound()
            }
            pane.reloadKeepingSelection()
            if !result.failures.isEmpty {
                var message = result.failures.joined(separator: "\n")
                if case .extract = operation { message += L10n.tr("\nEncrypted or unsupported archives can be opened with another application using Open With.") }
                alert = message
            }
            try? await Task.sleep(for: .seconds(1))
            transfers.jobs.removeAll { $0.id == job.id }
        }
    }
}
