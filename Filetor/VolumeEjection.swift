import AppKit
import Observation

/// Shared across windows so repeated clicks do not start overlapping requests for a volume.
@MainActor @Observable
final class VolumeEjection {
    static let shared = VolumeEjection()
    private var pending = Set<String>()

    func isPending(_ url: URL) -> Bool { pending.contains(url.standardizedFileURL.path) }

    func eject(_ url: URL, completion: @escaping (Error?) -> Void) {
        let url = url.standardizedFileURL
        guard pending.insert(url.path).inserted else { return }
        Task {
            defer { pending.remove(url.path) }
            do {
                let keys: Set<URLResourceKey> = [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsEjectableKey]
                let mounted = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys), options: [.skipHiddenVolumes])
                guard url.path != "/", url.isFileURL,
                      let volume = mounted?.first(where: { $0.standardizedFileURL.path == url.path }) else {
                    throw FileOperationSafety.failure(L10n.tr("This location is not a mounted disk that can be ejected."))
                }
                let metadata = try volume.resourceValues(forKeys: keys)
                var options: FileManager.UnmountOptions = [.withoutUI]
                // A network share or an internal data volume should only be unmounted individually.
                if metadata.volumeIsLocal == true && (metadata.volumeIsInternal == false || metadata.volumeIsEjectable == true) {
                    options.insert(.allPartitionsAndEjectDisk)
                }
                try await FileManager.default.unmountVolume(at: volume, options: options)
                completion(nil)
            } catch { completion(error) }
        }
    }
}
