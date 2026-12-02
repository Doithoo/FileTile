import Foundation

nonisolated enum ServerKind: String, CaseIterable, Identifiable {
    case smb, https, http, nfs, ftp, sftp, afp
    var id: Self { self }
    var title: String {
        switch self {
        case .smb: "SMB"
        case .https: "WebDAV (HTTPS)"
        case .http: "WebDAV (HTTP)"
        case .nfs: "NFS"
        case .ftp: L10n.tr("FTP (read-only)")
        case .sftp: L10n.tr("SFTP (external client)")
        case .afp: "AFP"
        }
    }
    var example: String {
        switch self {
        case .smb, .afp: "nas.local/media"
        case .https, .http: "cloud.example.com/dav/files"
        case .nfs: "server.local/exports/projects"
        case .ftp, .sftp: "files.example.com"
        }
    }
    var hint: String {
        switch self {
        case .smb: L10n.tr("For a NAS, Windows share, or another Mac. Enter a host or a shared folder.")
        case .https: L10n.tr("Enter the WebDAV endpoint provided by your server, including its path.")
        case .http: L10n.tr("This WebDAV connection is not encrypted. Use HTTPS if your server supports it.")
        case .nfs: L10n.tr("Enter the server and its exported directory. Access is usually granted by the server.")
        case .ftp: L10n.tr("Browse and copy files from the server. FTP does not encrypt your login.")
        case .sftp: L10n.tr("Opens an installed SFTP client. This does not mount a volume in FileTile.")
        case .afp: L10n.tr("Connect to a legacy Apple file share.")
        }
    }
    static var choices: [Self] {
        allCases.filter { $0 != .afp || FileManager.default.fileExists(atPath: "/System/Library/Filesystems/NetFSPlugins/afp.bundle") }
    }
}

nonisolated struct ServerAddress {
    let kind: ServerKind, url: URL
    static func parse(_ text: String, as preferred: ServerKind) throws -> Self {
        var raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        func invalid() -> Error { FileOperationSafety.failure(L10n.tr("Enter a server name or IP address, optionally followed by a port and path.")) }
        guard !raw.isEmpty, !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw invalid() }
        var kind = preferred
        if raw.hasPrefix("\\\\") {
            raw = String(raw.dropFirst(2)).replacingOccurrences(of: "\\", with: "/"); kind = .smb
        } else if let sep = raw.range(of: "://") {
            guard let explicit = ServerKind(rawValue: raw[..<sep.lowerBound].lowercased()), ServerKind.choices.contains(explicit) else {
                throw FileOperationSafety.failure(L10n.tr("This server type is not available. Choose a type from the menu."))
            }
            kind = explicit; raw = String(raw[sep.upperBound...])
        }
        guard !raw.contains("\\"), let c = URLComponents(string: kind.rawValue + "://" + raw) else { throw invalid() }
        guard c.user == nil, c.password == nil, c.query == nil, c.fragment == nil else {
            throw FileOperationSafety.failure(L10n.tr("Use an address without login details, query parameters, or a fragment. Sign in when prompted."))
        }
        let authority = raw.prefix { $0 != "/" }
        let portSuffix = authority.lastIndex(of: "]").map { authority[authority.index(after: $0)...] } ?? authority[...]
        if portSuffix.contains(":") {
            guard let port = c.port, (1...65535).contains(port) else { throw invalid() }
        }
        guard let host = c.host, !host.isEmpty,
              !host.hasPrefix("-"), !host.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              !host.contains(where: { $0.isWhitespace || "/@?#\\".contains($0) }),
              let url = c.url else { throw invalid() }
        guard kind != .nfs || c.path.split(separator: "/").first != nil else {
            throw FileOperationSafety.failure(L10n.tr("Include the NFS export path, for example server.local/exports/projects."))
        }
        return Self(kind: kind, url: url)
    }

    static func history(_ raw: String, adding new: URL? = nil) -> [String] {
        var seen = Set<String>()
        return ((new.map { [$0.absoluteString] } ?? []) + raw.components(separatedBy: "\n")).compactMap { entry in
            guard entry.contains("://"), let address = try? parse(entry, as: .smb) else { return nil }
            let value = address.url.absoluteString
            return seen.insert(value).inserted ? value : nil
        }.prefix(5).map { $0 }
    }
}
