import AppKit
import SwiftUI

extension Regression {
    static func serverConnectionTests() throws {
        func parsed(_ value: String, _ type: ServerKind = .smb) throws -> ServerAddress {
            try ServerAddress.parse(value, as: type)
        }
        try check(try parsed("nas.local/media").url.absoluteString == "smb://nas.local/media", "a NAS name needs no scheme")
        try check(try parsed(#"\\nas\shared\设计"#).url.path == "/shared/设计", "Windows share paths preserve Unicode folders")
        let web = try parsed("https://dav.example:8443/我的 文件")
        try check(web.kind == .https && web.url.port == 8443 && web.url.path == "/我的 文件", "pasted WebDAV URL selects HTTPS, preserves the port and encodes the path")
        try check(try parsed("[::1]:2049/exports", .nfs).url.port == 2049, "bracketed IPv6 with a custom port")
        for bad in ["", "/local", "file:///tmp", "ssh://host", "smb://name:secret@host/share", "https://host/path?secret=abc", "https://host/path#frag", "host:65536", "host:bad", "nfs://host", "a b/share"] {
            try check((try? parsed(bad)) == nil, "invalid or credential-bearing address rejected")
        }
        let recent = ServerAddress.history("smb://a/share\nsmb://me:secret@b/private\nhttps://c/path?secret=abc\nsmb://a/share", adding: web.url)
        try check(recent == [web.url.absoluteString, "smb://a/share"], "history migration removes credentials, tokens and duplicates")
        guard case .mounted(let path) = ServerMount.outcome(0, paths: ["/Volumes/team"]), path.path == "/Volumes/team",
              case .cancelled = ServerMount.outcome(-128, paths: []),
              case .alreadyMounted = ServerMount.outcome(EEXIST, paths: []),
              case .failed = ServerMount.outcome(EACCES, paths: ["/Volumes/old"]),
              case .failed = ServerMount.outcome(0, paths: []) else { throw FileOperationSafety.failure("Unexpected mount result") }
        try check(true, "only a successful mount with a path opens a pane")
        let app = AppModel()
        defer { app.stop() }
        let view = NSHostingView(rootView: ConnectSheet(app: app))
        try check(view.fittingSize.width >= 420 && view.fittingSize.height >= 200, "server connection form lays out at its native size")
    }
}
