import Foundation
import Testing
import TranscriptionService
@testable import MeetingDetailUI

/// Helper to build a default engine states dictionary.
private func defaultStates(
    apple: EngineDownloadState = .downloaded,
    whisper: EngineDownloadState = .downloaded,
    cohere: EngineDownloadState = .downloaded,
    parakeet: EngineDownloadState = .downloaded
) -> [SpeechEngine: EngineDownloadState] {
    [.apple: apple, .whisper: whisper, .cohere: cohere, .parakeet: parakeet]
}

@Suite("ReTranscribeMenuBuilder")
struct ReTranscribeMenuBuilderTests {
    // MARK: - Order

    @Test("Items are ordered Cohere, Parakeet, Apple, Whisper")
    func orderMatchesSheetOrder() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items.count == 4)
        #expect(items[0].engine == .cohere)
        #expect(items[1].engine == .parakeet)
        #expect(items[2].engine == .apple)
        #expect(items[3].engine == .whisper)
    }

    // MARK: - Current marker

    @Test("Engine shows current marker when it is the current engine")
    func currentMarkerShown() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(),
            appleAvailability: .available,
            currentEngine: .cohere
        )
        #expect(items[0].title == "Cohere Nano (current transcription)")
        #expect(items[0].isEnabled == true)
        #expect(items[1].title == "Parakeet")
        #expect(items[3].title == "Whisper")
    }

    @Test("Whisper shows current marker when it is the current engine")
    func whisperCurrentMarker() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(),
            appleAvailability: .available,
            currentEngine: .whisper
        )
        #expect(items[2].title == "Apple Speech")
        #expect(items[3].title == "Whisper (current transcription)")
    }

    @Test("No current marker when no versions exist")
    func noMarkerWhenNoVersions() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items[0].title == "Cohere Nano")
        #expect(items[2].title == "Apple Speech")
        #expect(items[3].title == "Whisper")
    }

    // MARK: - Apple unavailable

    @Test("Apple shows requires macOS 26 on macOS 15")
    func appleRequiresOSUpdate() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(apple: .notDownloaded),
            appleAvailability: .requiresOSUpdate(currentMajor: 15),
            currentEngine: .whisper
        )
        #expect(items[2].title == "Apple Speech (requires macOS 26)")
        #expect(items[2].isEnabled == false)
        // Whisper still enabled
        #expect(items[3].isEnabled == true)
    }

    @Test("Apple shows not available when SpeechTranscriber unavailable")
    func appleNotAvailable() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(apple: .notDownloaded),
            appleAvailability: .unavailable,
            currentEngine: .whisper
        )
        #expect(items[2].title == "Apple Speech (not available on this Mac)")
        #expect(items[2].isEnabled == false)
    }

    // MARK: - Download states

    @Test("Not downloaded shows reason")
    func notDownloaded() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(cohere: .notDownloaded),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items[0].title == "Cohere Nano (not downloaded)")
        #expect(items[0].isEnabled == false)
    }

    @Test("Downloading shows reason")
    func downloading() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(parakeet: .downloading(fraction: 0.5)),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items[1].title == "Parakeet (downloading\u{2026})")
        #expect(items[1].isEnabled == false)
    }

    @Test("Preparing shows downloading reason")
    func preparing() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(cohere: .preparing),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items[0].title == "Cohere Nano (downloading\u{2026})")
        #expect(items[0].isEnabled == false)
    }

    @Test("Download failed shows reason")
    func downloadFailed() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(whisper: .failed(message: "Disk full")),
            appleAvailability: .available,
            currentEngine: nil
        )
        #expect(items[3].title == "Whisper (download failed)")
        #expect(items[3].isEnabled == false)
    }

    // MARK: - Reason replaces current marker

    @Test("Disabled reason replaces current marker when engine is current but not ready")
    func reasonReplacesCurrentMarker() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(apple: .downloading(fraction: 0.3)),
            appleAvailability: .available,
            currentEngine: .apple
        )
        #expect(items[2].title == "Apple Speech (downloading\u{2026})")
        #expect(items[2].isEnabled == false)
    }

    // MARK: - All ready

    @Test("All ready, no current -- all enabled, none marked")
    func allReadyNoCurrent() {
        let items = ReTranscribeMenuBuilder.items(
            engineStates: defaultStates(),
            appleAvailability: .available,
            currentEngine: nil
        )
        for item in items {
            #expect(item.isEnabled == true)
        }
        #expect(items[0].title == "Cohere Nano")
        #expect(items[1].title == "Parakeet")
        #expect(items[2].title == "Apple Speech")
        #expect(items[3].title == "Whisper")
    }
}
