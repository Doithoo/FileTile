import SwiftUI

struct VaultSheet: View {
    let prompt: VaultPrompt
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var confirm = ""
    @State private var capacity = 16
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(prompt.create ? L10n.tr("New Vault…") : L10n.tr("Unlock Vault"), systemImage: "lock.shield")
                .font(.title2)
            Text(prompt.entry.name).font(.headline)
            Text(prompt.entry.image.deletingLastPathComponent().path).foregroundStyle(.secondary).lineLimit(2)
            SecureField(L10n.tr("Password"), text: $password)
            if prompt.create {
                SecureField(L10n.tr("Confirm password"), text: $confirm)
                Picker(L10n.tr("Maximum capacity"), selection: $capacity) {
                    ForEach([1, 16, 64, 256, 1024], id: \.self) { Text("\($0) GiB").tag($0) }
                }
                Text(L10n.tr("The image grows as you add files. A forgotten password cannot be recovered."))
                    .font(.callout)
            }
            Text(L10n.tr("While unlocked, other apps on this Mac can access the files."))
                .font(.callout).foregroundStyle(.secondary)
            if let error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button(L10n.tr("Cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(prompt.create ? L10n.tr("Create Vault") : L10n.tr("Unlock Vault")) {
                    working = true; error = nil
                    Task {
                        do {
                            try await VaultLibrary.shared.open(prompt, password: password, gigabytes: capacity)
                            password = ""; confirm = ""; dismiss()
                        } catch { self.error = error.localizedDescription; working = false }
                    }
                }.keyboardShortcut(.defaultAction)
                    .disabled(password.isEmpty || (prompt.create && password != confirm))
            }
        }
        .disabled(working).interactiveDismissDisabled(working)
        .padding(24).frame(width: 430)
    }
}

struct VaultSidebar: View {
    let app: AppModel
    let library = VaultLibrary.shared
    var body: some View {
        if !library.entries.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("Vaults")).font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(library.entries) { entry in
                    let attached = library.mounted[entry.id] != nil
                    HStack {
                        Button { app.showVault(entry) } label: {
                            Label(entry.name, systemImage: !library.verified ? "externaldrive" : attached ? "lock.open" : "lock")
                                .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if attached {
                            Button { app.lockVault(entry) } label: { Image(systemName: "lock.fill") }
                                .buttonStyle(.borderless).help(L10n.tr("Lock Vault"))
                                .accessibilityLabel(L10n.tr("Lock Vault"))
                        }
                    }.contextMenu {
                        Button(L10n.tr("Remove from Sidebar")) { library.forget(entry) }.disabled(!library.verified || attached)
                    }
                }
            }.padding(.horizontal, 8).disabled(library.busy)
        }
    }
}
