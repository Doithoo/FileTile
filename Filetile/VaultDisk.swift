import Foundation

/// macOS owns the encrypted format and authentication. Only the password pipe carries secrets.
nonisolated enum VaultDisk {
    struct Attachment: Sendable {
        let image: URL
        let encrypted: Bool
        let device: String
        let roots: [URL]
    }

    private static func run(_ arguments: [String], password: String? = nil) throws -> Data {
        let process = Process(), output = Pipe(), input = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = password == nil ? FileHandle.nullDevice : input.fileHandleForReading
        if let password {
            guard !password.isEmpty, password.utf8.count <= 512, !password.contains("\0") else {
                throw FileOperationSafety.failure(L10n.tr("Enter a password of 1 to 512 UTF-8 bytes."))
            }
            // The bounded input fits in the pipe before launch, even if hdiutil exits early.
            try input.fileHandleForWriting.write(contentsOf: Data(password.utf8) + Data([0]))
            try input.fileHandleForWriting.close()
        }
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message: String
            switch arguments.first {
            case "attach": message = L10n.tr("Could not unlock the vault. Check the password and reconnect the disk if needed.")
            case "detach": message = L10n.tr("The vault is still attached. Close files using it and try locking again.")
            case "create": message = L10n.tr("Could not create the vault. Check the location, free space and file name.")
            default: message = L10n.tr("Could not verify the disk image or its lock status.")
            }
            throw FileOperationSafety.failure(message)
        }
        return result
    }

    private static func plist(_ data: Data) throws -> [String: Any] {
        guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
        }
        return dict
    }

    static func create(_ image: URL, password: String, gigabytes: Int) throws {
        guard image.pathExtension.lowercased() == "sparsebundle", !FileOperationSafety.exists(image),
              (1...1024).contains(gigabytes) else { throw FileOperationSafety.failure(L10n.tr("Choose an unused vault name and location.")) }
        // Single volume, no partition map: one detach closes the entire encrypted device.
        _ = try run(["create", "-size", "\(gigabytes)g", "-layout", "NONE", "-fs", "Journaled HFS+",
                     "-type", "SPARSEBUNDLE", "-encryption", "AES-256", "-stdinpass", "-nospotlight",
                     "-volname", "Filetile Vault", image.path], password: password)
    }

    static func requireEncryption(_ image: URL) throws {
        guard try plist(run(["isencrypted", "-plist", image.path]))["encrypted"] as? Bool == true else {
            throw FileOperationSafety.failure(L10n.tr("Choose an encrypted disk image."))
        }
    }

    static func attached() throws -> [Attachment] {
        guard let images = try plist(run(["info", "-plist"]))["images"] as? [[String: Any]] else {
            throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
        }
        return try images.compactMap { image in
            guard let path = image["image-path"] as? String, path.hasPrefix("/") else { return nil }
            guard let entries = image["system-entities"] as? [[String: Any]],
                  let disk = entries.first?["dev-entry"] as? String, disk.hasPrefix("/dev/disk") else {
                throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
            }
            return Attachment(image: URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL,
                              encrypted: image["image-encrypted"] as? Bool == true, device: disk, roots: entries.compactMap { ($0["mount-point"] as? String).map { URL(fileURLWithPath: $0) } })
        }
    }

    static func matches(_ list: [Attachment], _ image: URL) -> [Attachment] {
        let path = image.resolvingSymlinksInPath().standardizedFileURL.path
        return list.filter { $0.image.path == path }
    }

    static func unlock(_ image: URL, at mount: URL, password: String) throws -> URL {
        try requireEncryption(image)
        let existing = matches(try attached(), image)
        guard existing.allSatisfy(\.encrypted) else { throw FileOperationSafety.failure(L10n.tr("Choose an encrypted disk image.")) }
        if let root = existing.flatMap(\.roots).first { return root }
        guard existing.isEmpty, !FileOperationSafety.exists(mount) else {
            throw FileOperationSafety.failure(L10n.tr("The mount location is busy. Eject the image in Disk Utility and try again."))
        }
        _ = try run(["attach", "-mount", "required", "-mountpoint", mount.path, "-nobrowse", "-noautoopen",
                     "-stdinpass", "-plist", image.path], password: password)
        guard let root = matches(try attached(), image).filter(\.encrypted).flatMap(\.roots).first else {
            throw FileOperationSafety.failure(L10n.tr("Could not verify the disk image or its lock status."))
        }
        return root
    }

    static func lock(_ image: URL) throws {
        let attachments = matches(try attached(), image)
        guard attachments.allSatisfy(\.encrypted) else { throw FileOperationSafety.failure(L10n.tr("Choose an encrypted disk image.")) }
        for attachment in attachments {
            _ = try run(["detach", attachment.device])  // Never force an unmount.
        }
        guard matches(try attached(), image).isEmpty else {
            throw FileOperationSafety.failure(L10n.tr("The vault is still attached. Close files using it and try locking again."))
        }
    }
}
