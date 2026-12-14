import Foundation

/// An ADTS AAC track measured from its frame headers (a Swift port of
/// `Tools/aac_track_report.py`).
///
/// Every ADTS frame holds exactly 1024 samples, so frames × 1024 / sample
/// rate is the exact track length.
public struct ADTSTrack: Sendable, Equatable {
    public static let samplesPerFrame = 1024

    /// The ADTS sampling-frequency index table.
    static let sampleRates = [
        96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050,
        16000, 12000, 11025, 8000, 7350
    ]

    /// The sample rate from the last parsed header; nil when no frame parsed.
    public let sampleRate: Int?
    /// The byte length of each parsed frame, in order.
    public let frameSizes: [Int]
    /// Why parsing stopped before the end of the data, or nil if the whole
    /// data parsed.
    public let error: String?

    /// Parses `data` frame by frame, stopping at the first bad header.
    public init(parsing data: Data) {
        let bytes = [UInt8](data)
        var index = 0
        var sizes: [Int] = []
        var rate: Int?
        var failure: String?
        while index + 7 <= bytes.count {
            guard bytes[index] == 0xFF, bytes[index + 1] & 0xF0 == 0xF0 else {
                failure = "lost ADTS sync at byte \(index) of \(bytes.count)"
                break
            }
            let rateIndex = Int((bytes[index + 2] >> 2) & 0x0F)
            guard rateIndex < Self.sampleRates.count else {
                failure = "invalid sample-rate index \(rateIndex) at byte \(index)"
                break
            }
            rate = Self.sampleRates[rateIndex]
            let length = (Int(bytes[index + 3] & 0x03) << 11)
                | (Int(bytes[index + 4]) << 3)
                | (Int(bytes[index + 5]) >> 5)
            guard length >= 7 else {
                failure = "bad frame length \(length) at byte \(index)"
                break
            }
            guard index + length <= bytes.count else {
                failure = "truncated frame at byte \(index): declares \(length) bytes but only \(bytes.count - index) remain"
                break
            }
            sizes.append(length)
            index += length
        }
        if failure == nil, index != bytes.count {
            failure = "\(bytes.count - index) trailing bytes"
        }
        sampleRate = rate
        frameSizes = sizes
        error = failure
    }

    /// The exact track length in seconds.
    public var duration: TimeInterval {
        guard let sampleRate, sampleRate > 0 else { return 0 }
        return Double(frameSizes.count * Self.samplesPerFrame) / Double(sampleRate)
    }
}
