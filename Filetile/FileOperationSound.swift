import AudioToolbox

/// The system-owned cues used by Finder on macOS 26. These desktop IDs
/// have no public symbolic constants. Keep the mapping here and recheck
/// it on new macOS releases; never dispose or ship system-owned sounds.
enum FileOperationSound: SystemSoundID {
    case transfer = 1
    case moveToTrash = 16
    case emptyTrash = 13

    func play() {
        AudioServicesPlaySystemSound(rawValue)
    }
}
