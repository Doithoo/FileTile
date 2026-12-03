import SwiftUI

struct ArchiveContentsSheet: View {
    let archive: URL, app: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var listing: ArchiveContents.Listing?
    @State private var selection: Set<String> = []
    @State private var pending: Set<String> = []
    @State private var confirming = false
    @State private var working = false
    @State private var error: String?
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("Manage Archive Contents…")).font(.headline)
            Text(verbatim: archive.lastPathComponent).foregroundStyle(.secondary)
            if let error { Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled) }
            if let listing {
                if listing.roots.isEmpty {
                    Text(L10n.tr("This archive is empty.")).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(listing.roots, children: \.children, selection: $selection) { node in
                        Label { Text(verbatim: node.name) } icon: {
                            Image(systemName: node.children == nil ? "doc" : "folder")
                        }.tag(node.id)
                    }.contextMenu(forSelectionType: String.self) { items in
                        if !items.isEmpty { Button(L10n.tr("Remove from Archive…")) { confirm(items) } }
                    }
                }
            } else if error == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
            HStack {
                Button(L10n.tr("Refresh")) { generation += 1 }.disabled(working)
                Button(L10n.tr("Remove from Archive…")) { confirm(selection) }
                    .disabled(selection.isEmpty || listing == nil || working)
                Spacer()
                if working { ProgressView().controlSize(.small) }
                Button(L10n.tr("Done")) { dismiss() }.disabled(working).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(minWidth: 500, minHeight: 380)
        .interactiveDismissDisabled(working)
        .task(id: generation) {
            selection = []; listing = nil; error = nil
            let control = TransferControl()
            let privateStage = VaultLibrary.shared.owner(of: archive) == nil ? nil : archive.deletingLastPathComponent()
            await withTaskCancellationHandler {
                do {
                    let result = try await Task.detached(priority: .userInitiated) {
                        try ArchiveContents.list(archive, control: control, stagingParent: privateStage)
                    }.value
                    if !Task.isCancelled { listing = result }
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            } onCancel: { control.cancelled = true }
        }
        .alert(L10n.tr("Remove from Archive?"), isPresented: $confirming) {
            Button(L10n.tr("Cancel"), role: .cancel) {}
            Button(L10n.tr("Remove"), role: .destructive) { remove() }
        } message: {
            let target = pending.count == 1 ? pending.first! : L10n.tr("\(pending.count) selected items")
            Text(L10n.tr("Remove “\(target)” from \(archive.lastPathComponent)? Selected folders include all their contents. Original files on disk are kept."))
        }
    }

    private func confirm(_ paths: Set<String>) {
        guard !working, !paths.isEmpty else { return }
        pending = paths; confirming = true
    }

    private func remove() {
        guard let listing, !working else { return }
        working = true
        let paths = pending
        Task {
            do { try await app.removeArchiveMembers(paths, from: archive, reviewed: listing.stamp); dismiss() }
            catch { self.error = error.localizedDescription; selection = []; self.listing = nil }
            working = false
        }
    }
}
