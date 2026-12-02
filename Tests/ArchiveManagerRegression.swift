import Foundation

extension Regression {
    static func archiveManagerTests(_ root: URL) async throws {
        let src = try folder(root, "manager-originals")
        let volume = ProcessInfo.processInfo.environment["FILETILE_TEST_ARCHIVE_VOLUME"].map { URL(fileURLWithPath: $0) } ?? root
        let output = try folder(volume, "manager-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: output) }
        let tree = try folder(src, "Tree"), other = try folder(tree, "Other")
        let literal = "照片[*?].txt"
        let a = try file(tree, literal, "remove me"), b = try file(other, literal, "keep me")
        let extra = try file(src, "extra.txt", "new")
        let c = TransferControl()
        for format in ArchiveOutputFormat.allCases {
            let packed = ArchiveOperations.compress([tree], in: output, format: format, control: c)
            guard let archive = packed.outputs.first else { throw FileOperationSafety.failure(packed.failures.joined()) }
            let baseline = try Data(contentsOf: archive)
            let addition = try ArchiveAddition.run([extra], into: archive, control: c)
            let added = try Data(contentsOf: archive)
            let first = try ArchiveContents.list(archive, control: c)
            try check(first.roots.contains { $0.id == "Tree" && $0.children?.contains { $0.name == "Other" } == true }, "\(format) tree")
            let removal = try ArchiveContents.remove(["Tree/" + literal, "extra.txt"], from: archive, reviewed: first.stamp, control: c)
            let removed = try Data(contentsOf: archive)
            let listing = try ArchiveContents.list(archive, control: c)
            let dest = try folder(root, "unpack-manager-" + format.suffix)
            let unpack = ArchiveOperations.extract([archive], in: dest, control: c)
            guard unpack.outputs.count == 1 else { throw FileOperationSafety.failure(unpack.failures.joined()) }
            try check(contents(dest.appending(path: "Tree/Other/" + literal)) == "keep me" && !FileTools.exists(dest.appending(path: "Tree/" + literal))
                      && !FileTools.exists(dest.appending(path: "extra.txt")) && contents(a) == "remove me" && contents(b) == "keep me", "\(format) precise multi-selection and original files")
            var message = await removal.toggle()
            try check(message == nil && (try Data(contentsOf: archive)) == added, "\(format) undo removal: \(message ?? "")")
            message = await addition.toggle()
            try check(message == nil && (try Data(contentsOf: archive)) == baseline, "\(format) undo addition")
            message = await addition.toggle()
            try check(message == nil && (try Data(contentsOf: archive)) == added, "\(format) redo addition")
            message = await removal.toggle()
            try check(message == nil && (try Data(contentsOf: archive)) == removed, "\(format) redo removal")
            let fresh = try ArchiveContents.list(archive, control: c)
            let empty = try ArchiveContents.remove(["Tree"], from: archive, reviewed: fresh.stamp, control: c)
            try check(try ArchiveContents.list(archive, control: c).roots.isEmpty, "\(format) remove last folder")
            message = await empty.toggle()
            try check(message == nil && (try Data(contentsOf: archive)) == removed, "\(format) restore last folder")
            let replacement = Data("external replacement".utf8)
            try replacement.write(to: archive, options: .atomic)
            message = await removal.toggle()
            try check(message != nil && (try Data(contentsOf: archive)) == replacement, "\(format) undo protects external edit")
            do {
                _ = try ArchiveContents.remove(["Tree"], from: archive, reviewed: listing.stamp, control: c)
                throw UnexpectedRemoval()
            } catch is UnexpectedRemoval { throw FileOperationSafety.failure("Edited a stale listing") }
            catch { try check(try Data(contentsOf: archive) == replacement, "\(format) reviewed version required") }
        }
    }

    private struct UnexpectedRemoval: Error {}
}
