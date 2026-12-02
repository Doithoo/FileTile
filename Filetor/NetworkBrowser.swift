import Foundation
import Observation
import AppKit

struct NetworkServer: Identifiable, Hashable {
    let name: String
    let type: String     // "_smb._tcp." or "_afp._tcp."
    var id: String { name }
}

/// Finds file servers on the local network (Bonjour) so they can be listed under Shared and mounted with a click.
@Observable
final class NetworkBrowser: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    var servers: [NetworkServer] = []
    var onError: ((String) -> Void)?
    var onMounted: ((URL) -> Void)?
    @ObservationIgnored private let ownName = Host.current().localizedName ?? ProcessInfo.processInfo.hostName

    @ObservationIgnored private var browsers: [NetServiceBrowser] = []
    @ObservationIgnored private let mountSession = ServerMount()
    @ObservationIgnored private var resolving: [NetService] = []

    func start() {
        guard browsers.isEmpty else { return }
        for type in ServerKind.choices.contains(.afp) ? ["_smb._tcp.", "_afp._tcp."] : ["_smb._tcp."] {
            let b = NetServiceBrowser()
            b.delegate = self
            b.searchForServices(ofType: type, inDomain: "local.")
            browsers.append(b)
        }
    }

    func stop() {
        mountSession.cancel()
        browsers.forEach { $0.stop(); $0.delegate = nil }
        resolving.forEach { $0.stop(); $0.delegate = nil }
        browsers.removeAll()
        resolving.removeAll()
    }

    /// Resolves the host name of the server, then macOS mounts it (and asks for the login).
    func connect(_ server: NetworkServer) {
        let svc = NetService(domain: "local.", type: server.type, name: server.name)
        svc.delegate = self
        resolving.append(svc)
        svc.resolve(withTimeout: 6)
    }

    private func mount(_ url: URL) {
        guard let target = try? ServerAddress.parse(url.absoluteString, as: .smb) else { return }
        mountSession.cancel()
        mountSession.start(target) { [weak self] outcome in
            switch outcome {
            case .mounted(let point): self?.onMounted?(point)
            case .alreadyMounted: self?.onError?(L10n.tr("This share is already mounted. Open it from Devices in the sidebar."))
            case .failed(let message): self?.onError?(message)
            case .cancelled: break
            }
        }
    }

    // MARK: Browser delegate

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        let item = NetworkServer(name: service.name, type: service.type)
        Task { @MainActor in
            if item.name == self.ownName { return }
            // One entry per computer; smb wins over afp.
            if let i = self.servers.firstIndex(where: { $0.name == item.name }) {
                if self.servers[i].type.hasPrefix("_afp"), item.type.hasPrefix("_smb") { self.servers[i] = item }
            } else {
                self.servers.append(item)
                self.servers.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
    }

    nonisolated func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        let name = service.name
        let type = service.type
        Task { @MainActor in
            self.servers.removeAll { $0.name == name && $0.type == type }
        }
    }

    // MARK: Resolve delegate

    nonisolated func netServiceDidResolveAddress(_ sender: NetService) {
        let host = (sender.hostName ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let scheme = sender.type.hasPrefix("_afp") ? "afp" : "smb"
        let port = sender.port
        let key = ObjectIdentifier(sender)
        Task { @MainActor in
            self.resolving.removeAll { ObjectIdentifier($0) == key }
            var parts = URLComponents()
            parts.scheme = scheme; parts.host = host
            if port > 0 { parts.port = port }
            if !host.isEmpty, let url = parts.url { self.mount(url) }
        }
    }

    nonisolated func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        let name = sender.name
        let key = ObjectIdentifier(sender)
        Task { @MainActor in
            self.resolving.removeAll { ObjectIdentifier($0) == key }
            self.onError?(L10n.tr("Couldn't reach \(name)."))
        }
    }
}
