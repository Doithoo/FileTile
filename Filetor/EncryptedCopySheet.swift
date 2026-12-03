import SwiftUI

struct EncryptedCopyRequest: Identifiable {
    let id = UUID()
    let sources: [URL]
    let directory: URL
    let decrypt: Bool
    let pane: PaneModel
}

extension AppModel {
    func encryptionDialog(_ urls: Set<URL>, in pane: PaneModel, decrypt: Bool = false, destination: URL? = nil) {
        let files = FileOperationSafety.topLevel(Array(urls)).sorted { $0.path < $1.path }
        guard let first = files.first else { return }
        activate(pane)
        encryptedCopyRequest = .init(sources: files, directory: destination ?? first.deletingLastPathComponent(), decrypt: decrypt, pane: pane)
    }

    func openItems(_ urls: Set<URL>, in pane: PaneModel) {
        if let protected = urls.first(where: EncryptedCopy.protectedHeader) {
            guard urls.count == 1 else { alert = L10n.tr("Open one encrypted archive at a time."); return }
            encryptionDialog([protected], in: pane, decrypt: true)
        } else { pane.open(urls) }
    }

    /// Keep queued work visible and prevent a quit or vault lock during file writes.
    func withEncryptionJob<T: Sendable>(_ title: String, _ operation: @escaping @Sendable (TransferControl) throws -> T) async throws -> T {
        let job = TransferJob(title: title)
        job.indeterminate = true
        transfers.jobs.append(job)
        defer { transfers.jobs.removeAll { $0.id == job.id } }
        guard await TransferScheduler.shared.acquire(job.id) else { throw CancellationError() }
        defer { TransferScheduler.shared.release(job.id) }
        return try await Task.detached(priority: .userInitiated) { try operation(job.control) }.value
    }
}

struct EncryptedCopySheet: View {
    let app: AppModel
    let request: EncryptedCopyRequest
    @Environment(\.dismiss) private var dismiss
    @State private var directory: URL
    @State private var name: String
    @State private var password = ""
    @State private var confirmation = ""
    @State private var error: String?
    @State private var running = false
    @State private var receipt: EncryptedCopy.Receipt?
    @State private var confirmTrash = false
    @FocusState private var passwordFocus: Bool

    init(app: AppModel, request: EncryptedCopyRequest) {
        self.app = app; self.request = request
        _directory = State(initialValue: request.directory)
        _name = State(initialValue: (request.sources.count == 1 ? request.sources[0].lastPathComponent : L10n.tr("Encrypted Files")) + ".7z")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(request.decrypt ? L10n.tr("Decrypt Archive…") : L10n.tr("Create Encrypted Copy…"), systemImage: request.decrypt ? "lock.open" : "lock")
                .font(.title2)
            if let receipt {
                Text(receipt.archive.lastPathComponent).font(.headline)
                Text(L10n.tr("Encrypted copy verified. The original items remain unencrypted."))
                HStack {
                    Button(L10n.tr("Move Originals to Trash…")) { confirmTrash = true }
                    Spacer()
                    Button(L10n.tr("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                if request.decrypt { Text(request.sources[0].lastPathComponent).font(.headline) }
                else { TextField(L10n.tr("Archive name"), text: $name) }
                HStack {
                    Image(systemName: "folder")
                    Text(directory.path).lineLimit(1).truncationMode(.middle).help(directory.path)
                    Spacer()
                    Button(L10n.tr("Choose Folder…")) {
                        let panel = NSOpenPanel()
                        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
                        panel.directoryURL = directory
                        if panel.runModal() == .OK, let chosen = panel.url { directory = chosen }
                    }
                }
                SecureField(L10n.tr("Password"), text: $password).focused($passwordFocus)
                if !request.decrypt { SecureField(L10n.tr("Confirm password"), text: $confirmation) }
                Text(request.decrypt ? L10n.tr("Decrypted files will be readable without a password. Existing items will not be overwritten.")
                     : L10n.tr("File names inside are encrypted. The archive name is visible. Lost passwords cannot be recovered."))
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button(request.decrypt ? L10n.tr("Decrypt") : L10n.tr("Create Encrypted Copy")) { start() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!EncryptedCopy.validPassword(password) || (!request.decrypt && (password != confirmation || name.isEmpty)))
                }
            }
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        }
        .disabled(running)
        .overlay { if running {
            HStack { ProgressView().controlSize(.small); Button(L10n.tr("Cancel")) { if let job = app.transfers.jobs.last(where: { $0.title == jobTitle }) { app.transfers.cancel(job) } } }
                .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        } }
        .onAppear { passwordFocus = true }
        .interactiveDismissDisabled(running)
        .alert(L10n.tr("Move Originals to Trash?"), isPresented: $confirmTrash) {
            Button(L10n.tr("Cancel"), role: .cancel) {}
            Button(L10n.tr("Move to Trash"), role: .destructive) { trashOriginals() }
        } message: {
            Text(L10n.tr("Plaintext remains in Trash. The 7z copy stores file contents, not all Mac metadata such as tags."))
        }
        .padding(24).frame(width: 460)
    }

    private var jobTitle: String { request.decrypt ? L10n.tr("Decrypt") : L10n.tr("Create Encrypted Copy") }

    private func start() {
        let sources = request.sources, dest = directory, secret = password
        let filename = name.lowercased().hasSuffix(".7z") ? name : name + ".7z"
        running = true; error = nil
        Task {
            defer { running = false }
            do {
                if request.decrypt {
                    let outputs = try await app.withEncryptionJob(jobTitle) { control in
                        try EncryptedCopy.decrypt(sources[0], in: dest, password: secret, control: control)
                    }
                    request.pane.navigateSelecting(Set(outputs))
                    dismiss()
                    app.alert = L10n.tr("Decryption complete. The selected result is not password-protected.")
                } else {
                    let verified = try await app.withEncryptionJob(jobTitle) { control in
                        try EncryptedCopy.create(sources, in: dest, name: filename, password: secret, control: control)
                    }
                    receipt = verified
                    request.pane.navigateSelecting(verified.archive)
                }
                password = ""; confirmation = ""
            } catch is CancellationError { dismiss() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func trashOriginals() {
        guard let receipt else { return }
        running = true; error = nil
        Task {
            defer { running = false }
            do {
                try await app.withEncryptionJob(jobTitle) { try receipt.checkOriginals(control: $0) }
                app.trash(Set(receipt.sources), allowPermanentFallback: false)
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}
