import AudioCapture
import AudioToolbox
import Foundation

/// M4A copies of a recording's tracks (`mic.m4a`, `system.m4a`), written next
/// to the AAC files once a test has finished, for listening only. Nothing
/// reads them: recording and every check use the AAC files.
///
/// Raw ADTS AAC has no duration and no seek index, so players estimate both
/// from the bitrate of the first frames. A track that starts near-silent and
/// then gets loud (no system audio, then music) plays with a wrong timeline:
/// a music pause at 53 s in `system.aac` showed at 1:14 in a player, and
/// Core Audio estimated a 77.48 s `system.aac` at 1458.6 s (2026-12-13). An
/// M4A file has a sample table, so players get its timeline right. The copy
/// decodes every ADTS frame in order to the end of the file (not to the
/// estimated length), so it keeps its track's exact timing.
enum ListeningCopies {
    /// The M4A copy of an AAC track.
    static func copyURL(for track: URL) -> URL {
        track.deletingPathExtension().appendingPathExtension("m4a")
    }

    /// Writes a copy of each track that exists; returns the copies written.
    /// A failed copy is skipped (and any partial file removed).
    @discardableResult
    static func write(for paths: CapturePaths) -> [URL] {
        [paths.micAAC, paths.systemAAC].compactMap { track in
            guard FileManager.default.fileExists(atPath: track.path) else { return nil }
            let copy = copyURL(for: track)
            do {
                try makeCopy(of: track, at: copy)
                return copy
            } catch {
                try? FileManager.default.removeItem(at: copy)
                return nil
            }
        }
    }

    private struct CopyError: Error {
        let step: String
        let status: OSStatus
    }

    private static func check(_ status: OSStatus, _ step: String) throws {
        guard status == noErr else { throw CopyError(step: step, status: status) }
    }

    /// Decodes `source` to float PCM and encodes it to an AAC M4A at `target`.
    private static func makeCopy(of source: URL, at target: URL) throws {
        var inputRef: ExtAudioFileRef?
        try check(ExtAudioFileOpenURL(source as CFURL, &inputRef), "open")
        guard let input = inputRef else { throw CopyError(step: "open", status: -1) }
        defer { ExtAudioFileDispose(input) }

        var fileFormat = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(ExtAudioFileGetProperty(input, kExtAudioFileProperty_FileDataFormat, &size, &fileFormat), "format")
        let channels = max(fileFormat.mChannelsPerFrame, 1)
        var client = AudioStreamBasicDescription(
            mSampleRate: fileFormat.mSampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4 * channels,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4 * channels,
            mChannelsPerFrame: channels,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        try check(ExtAudioFileSetProperty(input, kExtAudioFileProperty_ClientDataFormat, size, &client), "input client")

        var outputFormat = AudioStreamBasicDescription()
        outputFormat.mSampleRate = fileFormat.mSampleRate
        outputFormat.mFormatID = kAudioFormatMPEG4AAC
        outputFormat.mChannelsPerFrame = channels
        var outputRef: ExtAudioFileRef?
        try check(
            ExtAudioFileCreateWithURL(
                target as CFURL, kAudioFileM4AType, &outputFormat, nil,
                AudioFileFlags.eraseFile.rawValue, &outputRef
            ),
            "create"
        )
        guard let output = outputRef else { throw CopyError(step: "create", status: -1) }
        // Disposing finalises the M4A (its sample table).
        defer { ExtAudioFileDispose(output) }
        try check(ExtAudioFileSetProperty(output, kExtAudioFileProperty_ClientDataFormat, size, &client), "output client")

        let framesPerRead: UInt32 = 4096
        var samples = [Float](repeating: 0, count: Int(framesPerRead * channels))
        try samples.withUnsafeMutableBytes { bytes in
            while true {
                var buffers = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: channels,
                        mDataByteSize: UInt32(bytes.count),
                        mData: bytes.baseAddress
                    )
                )
                var frames = framesPerRead
                try check(ExtAudioFileRead(input, &frames, &buffers), "read")
                if frames == 0 { break }
                try check(ExtAudioFileWrite(output, frames, &buffers), "write")
            }
        }
    }
}
