import CoreAudio
import Foundation

// MARK: - Route supervisor reads

extension CoreAudioHelpers {
    /// The process tap's stream format (`kAudioTapPropertyFormat`), or nil if
    /// the query fails.
    static func tapFormat(_ tapID: AudioObjectID) -> AudioStreamBasicDescription? {
        getPropertyData(
            objectID: tapID,
            address: AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            ),
            type: AudioStreamBasicDescription.self
        )
    }
}
