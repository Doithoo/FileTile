import AudioToolbox
import Foundation

/// App-lifetime sounds played through macOS's interface sound effects channel.
struct FileOperationSound {
    static let trash = Self("TrashClick")
    static let move = Self("MoveThud")

    private let id: SystemSoundID?

    private init(_ name: String) {
        var sound: SystemSoundID = 0
        if let url = Bundle.main.url(forResource: name, withExtension: "wav"),
           AudioServicesCreateSystemSoundID(url as CFURL, &sound) == noErr {
            id = sound
        } else {
            id = nil
        }
    }

    func play() {
        if let id { AudioServicesPlaySystemSound(id) }
    }
}
