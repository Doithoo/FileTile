import AppKit
import NetFS

/// Owns the NetFS request until completion or cancellation. Ignore late callbacks
/// after the panel closes or a new attempt starts.
@Observable
final class ServerMount {
    private(set) var busy = false
    @ObservationIgnored private var request: AsyncRequestID?
    @ObservationIgnored private var attempt: UUID?

    enum Outcome { case mounted(URL), alreadyMounted, cancelled, failed(String) }

    func start(_ address: ServerAddress, guest: Bool = false, completion: @escaping (Outcome) -> Void) {
        guard !busy else { return }
        busy = true
        let id = UUID()
        attempt = id
        let options = NSMutableDictionary(dictionary: ["UIOption": "AllowUI"])
        if guest { options["Guest"] = true }
        let flags = NSMutableDictionary()
        if address.kind == .ftp { flags["MountFlags"] = NSNumber(value: MNT_RDONLY) }
        let status = NetFSMountURLAsync(address.url as CFURL, nil, nil, nil, options, flags, &request, .main) {
            [weak self] code, _, points in
            let paths = points as? [String] ?? []
            Task { @MainActor in self?.finish(id, status: code, paths: paths, completion: completion) }
        }
        if status != 0 { finish(id, status: status, paths: [], completion: completion) }
    }

    private func finish(_ id: UUID, status: Int32, paths: [String], completion: (Outcome) -> Void) {
        guard attempt == id else { return }
        busy = false; attempt = nil; request = nil
        completion(Self.outcome(status, paths: paths))
    }

    static func outcome(_ status: Int32, paths: [String]) -> Outcome {
        if status == 0 || status == EEXIST {
            if let path = paths.first(where: { $0.hasPrefix("/") }) { return .mounted(URL(filePath: path)) }
            if status == EEXIST { return .alreadyMounted }
        }
        if status == -128 || status == ECANCELED { return .cancelled }
        switch status {
        case EACCES, EPERM, EAUTH: return .failed(L10n.tr("Access was denied. Check your account and the server’s sharing permissions."))
        case ENOENT, -5998, -6003: return .failed(L10n.tr("The shared folder was not found. Check its name and path."))
        default: return .failed(L10n.tr("Could not mount the share. Check the address, network connection, and server settings. Error: \(status)."))
        }
    }

    func cancel() {
        attempt = nil; busy = false
        if let request { _ = NetFSMountURLCancel(request) }
        request = nil
    }
}
