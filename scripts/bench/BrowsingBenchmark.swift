import Foundation

/// An opt-in release-optimized probe. All files live in a disposable directory.
@main
struct BrowsingBenchmark {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("FileTile-benchmark-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        var folders: [URL] = []
        for i in 0..<5000 {
            if i % 80 == 0 {
                let folder = root.appendingPathComponent("目录-\(i)", isDirectory: true)
                try fm.createDirectory(at: folder, withIntermediateDirectories: false)
                folders.append(folder)
            } else {
                try Data().write(to: root.appendingPathComponent("File-\(i).txt"))
            }
        }
        let pane = PaneModel(url: root)
        var samples: [[Double]] = [[], [], []]
        func timed(_ action: () throws -> Void) rethrows -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            try action()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        }
        for trial in 0...5 {
            try autoreleasepool {
                var items: [FileItem] = []
                let read = try timed { items = try PaneModel.readDirectory(root, hidden: false) }
                pane.items = items
                let sort = timed { precondition(pane.sortedItems.count == 5000) }
                let select = timed { precondition(FileOperationSafety.topLevel(folders).count == folders.count) }
                if trial > 0 {
                    for (i, ms) in [read, sort, select].enumerated() { samples[i].append(ms) }
                }
            }
        }
        for (label, values) in zip(["read_5000", "sort_5000", "prepare_63_sibling_folders"], samples) {
            print("\(label) median_ms=\(String(format: "%.2f", values.sorted()[2])) samples_ms=\(values.map { String(format: "%.2f", $0) }.joined(separator: ","))")
        }
    }
}
