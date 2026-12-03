import SwiftUI

struct ConnectSheet: View {
    let app: AppModel
    @Environment(\.dismiss) private var dismiss
    @AppStorage("recentServers") private var recentRaw = ""
    @State private var kind = ServerKind.smb
    @State private var address = ""
    @State private var guest = false
    @State private var notice: String?
    @State private var mount = ServerMount()
    @State private var handoff: UUID?
    @FocusState private var focused: Bool

    private var parsed: Result<ServerAddress, Error> { Result { try ServerAddress.parse(address, as: kind) } }
    private var endpoint: ServerAddress? { try? parsed.get() }
    private var recents: [String] { ServerAddress.history(recentRaw) }
    private var busy: Bool { mount.busy || handoff != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label { Text(L10n.tr("Connect to Server")).font(.title2.weight(.semibold)) }
                icon: { Image(systemName: "network").font(.title2).foregroundStyle(Color.filetile) }
            Text(kind == .sftp ? L10n.tr("Browse remote files using your SFTP application.") : L10n.tr("Mount a shared folder to browse its files in this pane. Mounted shares also appear under Devices."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            Picker(L10n.tr("Server type"), selection: Binding(get: { kind }, set: changeType)) {
                ForEach(ServerKind.choices) { Text($0.title).tag($0) }
            }.disabled(busy)
            VStack(alignment: .leading, spacing: 5) {
                Text(L10n.tr("Server address")).font(.headline)
                TextField(kind.rawValue + "://" + kind.example, text: $address)
                    .textFieldStyle(.roundedBorder).focused($focused).disabled(busy)
                    .accessibilityLabel(L10n.tr("Server address"))
                    .onSubmit(connect)
                    .onChange(of: address) { _, value in
                        notice = nil
                        if let parsed = try? ServerAddress.parse(value, as: kind) { kind = parsed.kind }
                    }
                Text(kind.hint).font(.callout).foregroundStyle(.secondary)
            }
            if [.smb, .https, .http, .ftp, .afp].contains(kind) {
                Toggle(L10n.tr("Connect as guest"), isOn: $guest).disabled(busy)
                    .help(L10n.tr("Leave this off to let macOS ask for credentials if needed."))
            }
            if let notice {
                Label { Text(notice).textSelection(.enabled) } icon: { Image(systemName: "info.circle") }
            } else if !address.isEmpty, case let .failure(error) = parsed {
                Text(error.localizedDescription).font(.callout).foregroundStyle(.secondary)
            } else if let endpoint {
                Text(verbatim: endpoint.url.absoluteString).font(.callout.monospaced()).foregroundStyle(.secondary)
                    .lineLimit(2).truncationMode(.middle)
            }
            Divider()
            HStack {
                if !recents.isEmpty {
                    Menu(L10n.tr("Recent servers")) {
                        ForEach(recents, id: \.self) { value in
                            Button { address = value; focused = true } label: { Text(verbatim: value) }
                        }
                        Divider()
                        Button(L10n.tr("Clear History")) { recentRaw = "" }
                    }.fixedSize().disabled(busy)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small).accessibilityLabel(L10n.tr("Connecting…")) }
                Button(L10n.tr("Cancel")) { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Button(kind == .sftp ? L10n.tr("Open Client") : L10n.tr("Connect"), action: connect)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(endpoint == nil || busy)
            }
        }
        .padding(24).frame(width: 480)
        .onAppear {
            let clean = recents.joined(separator: "\n")
            if recentRaw != clean { recentRaw = clean }
            focused = true
        }
        .onDisappear { cancel() }
    }

    private func changeType(_ next: ServerKind) {
        if let sep = address.range(of: "://") { address = String(address[sep.upperBound...]) }
        else if address.hasPrefix("\\\\") {
            address = String(address.dropFirst(2)).replacingOccurrences(of: "\\", with: "/")
        }
        kind = next; notice = nil; focused = true
    }

    private func remember(_ url: URL) { recentRaw = ServerAddress.history(recentRaw, adding: url).joined(separator: "\n") }
    private func cancel() { mount.cancel(); handoff = nil }

    private func connect() {
        guard !busy, let endpoint else { return }
        notice = nil
        if endpoint.kind == .sftp {
            guard let client = NSWorkspace.shared.urlForApplication(toOpen: endpoint.url) else {
                notice = L10n.tr("No application is registered for SFTP. Install a compatible SFTP client, then try again.")
                return
            }
            let token = UUID()
            handoff = token
            NSWorkspace.shared.open([endpoint.url], withApplicationAt: client, configuration: .init()) { _, error in
                Task { @MainActor in
                    guard handoff == token else { return }
                    handoff = nil
                    if let error { notice = error.localizedDescription }
                    else { remember(endpoint.url); dismiss() }
                }
            }
            return
        }
        let pane = app.active
        mount.start(endpoint, guest: guest && endpoint.kind != .nfs) { outcome in
            switch outcome {
            case .mounted(let path): remember(endpoint.url); pane.navigate(to: path); dismiss()
            case .alreadyMounted: remember(endpoint.url); notice = L10n.tr("This share is already mounted. Open it from Devices in the sidebar.")
            case .cancelled: notice = nil
            case .failed(let message): notice = message
            }
        }
    }
}
