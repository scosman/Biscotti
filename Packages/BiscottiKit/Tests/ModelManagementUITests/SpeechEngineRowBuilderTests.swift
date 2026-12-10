import Testing
import TranscriptionService
@testable import ModelManagementUI

// MARK: - Helpers

/// Builds a base snapshot with reasonable defaults: Apple available,
/// all engines downloaded, target Cohere, recommended Cohere, no in-flight work.
private func baseSnapshot(
    availability: AppleSpeechAvailability = .available,
    recommended: SpeechEngine = .cohere,
    target: SpeechEngine = .cohere,
    apple: EngineDownloadState = .downloaded,
    whisper: EngineDownloadState = .downloaded,
    cohere: EngineDownloadState = .downloaded,
    parakeet: EngineDownloadState = .downloaded,
    hasEnoughDisk: [SpeechEngine: Bool] = [
        .apple: true, .whisper: true, .cohere: true, .parakeet: true
    ],
    isAnyDownloadInFlight: Bool = false,
    isJobInFlight: Bool = false,
    osMajor: Int = 26,
    languages: [SpeechEngine: LanguageTraitInput] = [:]
) -> SpeechEngineSnapshot {
    SpeechEngineSnapshot(
        availability: availability,
        recommended: recommended,
        target: target,
        apple: apple,
        whisper: whisper,
        cohere: cohere,
        parakeet: parakeet,
        hasEnoughDisk: hasEnoughDisk,
        isAnyDownloadInFlight: isAnyDownloadInFlight,
        isJobInFlight: isJobInFlight,
        osMajor: osMajor,
        languages: languages
    )
}

/// Returns the row for a given engine from the builder output.
private func engineRow(
    for engine: SpeechEngine,
    in snap: SpeechEngineSnapshot
) -> SpeechEngineRow {
    // swiftlint:disable:next force_unwrapping
    SpeechEngineRowBuilder.rows(snap).first(where: { $0.engine == engine })!
}

// MARK: - Row ordering, recommended badge, Apple states

@Suite("SpeechEngineRowBuilder -- ordering and Apple")
struct SpeechEngineRowBuilderAppleTests {
    @Test("Returns four rows in sheet order: Cohere, Parakeet, Apple, Whisper")
    func rowOrder() {
        let rows = SpeechEngineRowBuilder.rows(baseSnapshot())
        #expect(rows.count == 4)
        #expect(rows[0].engine == .cohere)
        #expect(rows[1].engine == .parakeet)
        #expect(rows[2].engine == .apple)
        #expect(rows[3].engine == .whisper)
    }

    // MARK: - Recommended badge

    @Test("Recommended badge follows snapshot.recommended")
    func recommendedBadge() {
        let snap = baseSnapshot(recommended: .cohere)
        #expect(engineRow(for: .cohere, in: snap).isRecommended == true)
        #expect(engineRow(for: .parakeet, in: snap).isRecommended == false)
        #expect(engineRow(for: .apple, in: snap).isRecommended == false)
        #expect(engineRow(for: .whisper, in: snap).isRecommended == false)

        let snap2 = baseSnapshot(recommended: .parakeet)
        #expect(engineRow(for: .cohere, in: snap2).isRecommended == false)
        #expect(engineRow(for: .parakeet, in: snap2).isRecommended == true)
    }

    // MARK: - Apple unavailable states

    @Test("Apple row is unavailable on macOS 15")
    func appleUnavailableMacOS15() {
        let snap = baseSnapshot(
            availability: .requiresOSUpdate(currentMajor: 15),
            apple: .notDownloaded
        )
        let row = engineRow(for: .apple, in: snap)
        #expect(row.unavailable == .requiresOSUpdate)
        #expect(row.selection == .none)
        #expect(row.action == .none)
        #expect(row.progress == .none)
    }

    @Test("Apple row is unavailable on non-Apple-silicon Mac")
    func appleUnavailableHardware() {
        let snap = baseSnapshot(
            availability: .unavailable,
            apple: .notDownloaded
        )
        let row = engineRow(for: .apple, in: snap)
        #expect(row.unavailable == .notAvailable)
        #expect(row.selection == .none)
        #expect(row.action == .none)
    }

    // MARK: - Apple available states

    @Test("Apple ready and target shows isDefault")
    func appleReadyTarget() {
        let snap = baseSnapshot(target: .apple, apple: .downloaded)
        let row = engineRow(for: .apple, in: snap)
        #expect(row.unavailable == nil)
        #expect(row.selection == .isDefault)
        #expect(row.action == .none)
        #expect(row.progress == .none)
    }

    @Test("Apple ready but not target shows choose")
    func appleReadyNotTarget() {
        let snap = baseSnapshot(target: .cohere, apple: .downloaded)
        #expect(engineRow(for: .apple, in: snap).selection == .choose)
    }

    @Test("Apple not downloaded shows download action")
    func appleNotDownloaded() {
        let snap = baseSnapshot(apple: .notDownloaded)
        let row = engineRow(for: .apple, in: snap)
        #expect(row.selection == .none)
        #expect(row.action == .download(enabled: true))
    }

    @Test("Apple download disabled when another download is in flight")
    func appleDownloadDisabledInFlight() {
        let snap = baseSnapshot(
            apple: .notDownloaded,
            isAnyDownloadInFlight: true
        )
        #expect(engineRow(for: .apple, in: snap).action == .download(enabled: false))
    }

    @Test("Apple downloading with determinate progress")
    func appleDownloadingDeterminate() {
        let snap = baseSnapshot(apple: .downloading(fraction: 0.42))
        let row = engineRow(for: .apple, in: snap)
        #expect(row.progress == .determinate(0.42))
        #expect(row.action == .none)
    }

    @Test("Apple downloading with indeterminate progress")
    func appleDownloadingIndeterminate() {
        let snap = baseSnapshot(apple: .downloading(fraction: nil))
        let row = engineRow(for: .apple, in: snap)
        #expect(row.progress == .indeterminate)
        #expect(row.action == .none)
    }

    @Test("Apple failed shows retry")
    func appleFailed() {
        let snap = baseSnapshot(apple: .failed(message: "Network error"))
        let row = engineRow(for: .apple, in: snap)
        #expect(row.progress == .failed("Network error"))
        #expect(row.action == .retry)
    }

    // MARK: - Apple traits

    @Test("Apple traits when ready")
    func appleTraitsReady() {
        let snap = baseSnapshot(apple: .downloaded)
        let row = engineRow(for: .apple, in: snap)
        #expect(row.traits.count >= 3)
        #expect(row.traits.contains(where: { $0.text.contains("faster") && $0.isPro }))
        #expect(row.traits.contains(where: { $0.text == "No custom vocabulary" && !$0.isPro }))
    }

    @Test("Apple showLocaleLine true when available")
    func appleShowLocaleLineWhenAvailable() {
        let snap = baseSnapshot(apple: .downloaded)
        let row = engineRow(for: .apple, in: snap)
        #expect(row.showLocaleLine == true)
    }

    @Test("Apple showLocaleLine false when unavailable")
    func appleShowLocaleLineWhenUnavailable() {
        let snap = baseSnapshot(
            availability: .requiresOSUpdate(currentMajor: 15),
            apple: .notDownloaded
        )
        let row = engineRow(for: .apple, in: snap)
        #expect(row.showLocaleLine == false)
    }
}

// MARK: - Whisper, Cohere, Parakeet states, names, and technical lines

@Suite("SpeechEngineRowBuilder -- Whisper, Cohere, Parakeet")
struct SpeechEngineRowBuilderEngineTests {
    // MARK: - Whisper states

    @Test("Whisper ready and target shows isDefault and delete")
    func whisperReadyTarget() {
        let snap = baseSnapshot(target: .whisper, whisper: .downloaded)
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.unavailable == nil)
        #expect(row.selection == .isDefault)
        #expect(row.action == .delete(enabled: true))
    }

    @Test("Whisper ready but not target shows choose and delete")
    func whisperReadyNotTarget() {
        let snap = baseSnapshot(target: .cohere, whisper: .downloaded)
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.selection == .choose)
        #expect(row.action == .delete(enabled: true))
    }

    @Test("Whisper delete disabled during transcription job")
    func whisperDeleteDisabledDuringJob() {
        let snap = baseSnapshot(
            target: .whisper,
            whisper: .downloaded,
            isJobInFlight: true
        )
        #expect(engineRow(for: .whisper, in: snap).action == .delete(enabled: false))
    }

    @Test("Whisper not downloaded shows download")
    func whisperNotDownloaded() {
        let snap = baseSnapshot(whisper: .notDownloaded)
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.selection == .none)
        #expect(row.action == .download(enabled: true))
    }

    @Test("Whisper download disabled when another download is in flight")
    func whisperDownloadDisabledInFlight() {
        let snap = baseSnapshot(
            whisper: .notDownloaded,
            isAnyDownloadInFlight: true
        )
        #expect(engineRow(for: .whisper, in: snap).action == .download(enabled: false))
    }

    @Test("Whisper download disabled with insufficient disk")
    func whisperDownloadDisabledNoDisk() {
        let snap = baseSnapshot(
            whisper: .notDownloaded,
            hasEnoughDisk: [.apple: true, .whisper: false, .cohere: true, .parakeet: true]
        )
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.action == .download(enabled: false))
        #expect(row.progress == .insufficientDisk)
    }

    @Test("Whisper downloading shows indeterminate progress")
    func whisperDownloading() {
        let snap = baseSnapshot(whisper: .downloading(fraction: nil))
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.progress == .indeterminate)
        #expect(row.action == .none)
    }

    @Test("Whisper failed shows retry")
    func whisperFailed() {
        let snap = baseSnapshot(whisper: .failed(message: "Disk full"))
        let row = engineRow(for: .whisper, in: snap)
        #expect(row.progress == .failed("Disk full"))
        #expect(row.action == .retry)
    }

    // MARK: - Whisper traits

    @Test("Whisper has custom vocabulary trait")
    func whisperVocabTrait() {
        let row = engineRow(for: .whisper, in: baseSnapshot())
        #expect(row.traits.contains(where: { $0.text == "Custom vocabulary" && $0.isPro }) == true)
    }

    @Test("Whisper technical line is correct")
    func whisperTechLine() {
        #expect(
            engineRow(for: .whisper, in: baseSnapshot()).technicalLine
                == "Whisper V3 Turbo \u{00B7} 626 MB"
        )
    }

    // MARK: - Cohere states

    @Test("Cohere ready and target shows isDefault and delete")
    func cohereReadyTarget() {
        let snap = baseSnapshot(target: .cohere, cohere: .downloaded)
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.selection == .isDefault)
        #expect(row.action == .delete(enabled: true))
    }

    @Test("Cohere not downloaded shows download")
    func cohereNotDownloaded() {
        let snap = baseSnapshot(cohere: .notDownloaded)
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.selection == .none)
        #expect(row.action == .download(enabled: true))
    }

    @Test("Cohere download disabled with insufficient disk")
    func cohereDownloadDisabledNoDisk() {
        let snap = baseSnapshot(
            cohere: .notDownloaded,
            hasEnoughDisk: [.apple: true, .whisper: true, .cohere: false, .parakeet: true]
        )
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.action == .download(enabled: false))
        #expect(row.progress == .insufficientDisk)
    }

    @Test("Cohere preparing shows preparing progress")
    func coherePreparing() {
        let snap = baseSnapshot(cohere: .preparing)
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.progress == .preparing)
        #expect(row.action == .none)
    }

    @Test("Cohere failed shows retry")
    func cohereFailed() {
        let snap = baseSnapshot(cohere: .failed(message: "Network error"))
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.progress == .failed("Network error"))
        #expect(row.action == .retry)
    }

    // MARK: - Parakeet states

    @Test("Parakeet ready but not target shows choose and delete")
    func parakeetReadyNotTarget() {
        let snap = baseSnapshot(target: .cohere, parakeet: .downloaded)
        let row = engineRow(for: .parakeet, in: snap)
        #expect(row.selection == .choose)
        #expect(row.action == .delete(enabled: true))
    }

    @Test("Parakeet not downloaded shows download")
    func parakeetNotDownloaded() {
        let snap = baseSnapshot(parakeet: .notDownloaded)
        #expect(engineRow(for: .parakeet, in: snap).action == .download(enabled: true))
    }

    @Test("Parakeet preparing shows preparing progress")
    func parakeetPreparing() {
        let snap = baseSnapshot(parakeet: .preparing)
        #expect(engineRow(for: .parakeet, in: snap).progress == .preparing)
    }

    // MARK: - Names

    @Test("Row names are correct")
    func rowNames() {
        let rows = SpeechEngineRowBuilder.rows(baseSnapshot())
        #expect(rows[0].name == "Cohere Nano")
        #expect(rows[1].name == "Parakeet")
        #expect(rows[2].name == "Apple Speech")
        #expect(rows[3].name == "Whisper")
    }

    // MARK: - Technical lines

    @Test("Cohere technical line")
    func cohereTechLine() {
        #expect(
            engineRow(for: .cohere, in: baseSnapshot()).technicalLine
                == "Cohere Transcribe 2.0 Nano \u{00B7} 510 MB"
        )
    }

    @Test("Parakeet technical line")
    func parakeetTechLine() {
        #expect(
            engineRow(for: .parakeet, in: baseSnapshot()).technicalLine
                == "Parakeet TDT 0.6B \u{00B7} 630 MB"
        )
    }

    @Test("Apple technical line when ready")
    func appleTechLineReady() {
        let snap = baseSnapshot(apple: .downloaded, osMajor: 26)
        #expect(engineRow(for: .apple, in: snap).technicalLine == "SpeechTranscriber \u{00B7} macOS 26")
    }

    @Test("Apple technical line when not ready includes system download")
    func appleTechLineNotReady() {
        let snap = baseSnapshot(apple: .notDownloaded, osMajor: 26)
        #expect(
            engineRow(for: .apple, in: snap).technicalLine
                == "SpeechTranscriber \u{00B7} macOS 26 \u{00B7} system download"
        )
    }
}

// MARK: - Language trait integration

@Suite("SpeechEngineRowBuilder -- language traits")
struct SpeechEngineRowBuilderLanguageTraitTests {
    @Test("Whisper row language trait has help text when input provided")
    func whisperLangHelp() {
        let snap = baseSnapshot(
            languages: [.whisper: LanguageTraitInput(codes: ["en", "es", "fr"], mode: .auto)]
        )
        let row = engineRow(for: .whisper, in: snap)
        // Should have a language trait with count
        let langTrait = row.traits.first(where: { $0.text.contains("3 languages") })
        #expect(langTrait != nil)
        #expect(langTrait?.isPro == true)
        #expect(langTrait?.help != nil)
    }

    @Test("Whisper row fallback when no language input")
    func whisperLangFallback() {
        let snap = baseSnapshot() // no languages dict
        let row = engineRow(for: .whisper, in: snap)
        let langTrait = row.traits.first(where: { $0.text.contains("100 languages") })
        #expect(langTrait != nil)
        #expect(langTrait?.help == nil) // fallback has no help
    }

    @Test("Cohere row language count is 14 when input provided")
    func cohereLangCount() {
        let codes = ["en", "es", "fr", "de", "pt", "it", "zh", "ja", "ko", "ru", "ar", "hi", "nl", "pl"]
        let snap = baseSnapshot(
            languages: [.cohere: LanguageTraitInput(codes: codes, mode: .auto)]
        )
        let row = engineRow(for: .cohere, in: snap)
        #expect(row.traits.contains(where: { $0.text == "14 languages, auto-detection" }))
    }

    @Test("Apple row language trait in manual mode is not pro")
    func appleLangManualNotPro() {
        let snap = baseSnapshot(
            apple: .downloaded,
            languages: [.apple: LanguageTraitInput(codes: ["en", "fr", "de"], mode: .manual(defaultCode: "en"))]
        )
        let row = engineRow(for: .apple, in: snap)
        let langTrait = row.traits.first(where: { $0.text.contains("3 languages") })
        #expect(langTrait != nil)
        #expect(langTrait?.isPro == false)
    }

    @Test("Apple row language trait unavailable mode shows Manual selection")
    func appleLangUnavailable() {
        let snap = baseSnapshot(
            availability: .requiresOSUpdate(currentMajor: 15),
            apple: .notDownloaded,
            languages: [.apple: LanguageTraitInput(codes: [], mode: .unavailable)]
        )
        let row = engineRow(for: .apple, in: snap)
        let langTrait = row.traits.first(where: { $0.text == "Manual selection" })
        #expect(langTrait != nil)
        #expect(langTrait?.isPro == false)
    }

    @Test("Parakeet row language trait has help text")
    func parakeetLangHelp() {
        let codes = [
            "en", "es", "fr", "de", "pt", "it", "zh", "ja", "ko", "ru",
            "ar", "hi", "nl", "pl", "tr", "sv", "uk", "vi", "id", "cs",
            "bn", "ms", "fa", "th", "ta"
        ]
        let snap = baseSnapshot(
            languages: [.parakeet: LanguageTraitInput(codes: codes, mode: .auto)]
        )
        let row = engineRow(for: .parakeet, in: snap)
        let langTrait = row.traits.first(where: { $0.text.contains("25 languages") })
        #expect(langTrait != nil)
        #expect(langTrait?.help != nil)
        // 25 > 16 so help should have "All languages:" section
        #expect(langTrait?.help?.contains("All languages:") == true)
    }

    @Test("Non-Apple rows do not show locale line")
    func nonAppleNoLocaleLine() {
        let snap = baseSnapshot()
        for engine: SpeechEngine in [.whisper, .cohere, .parakeet] {
            let row = engineRow(for: engine, in: snap)
            #expect(row.showLocaleLine == false)
        }
    }
}

// MARK: - Licence attribution

@Suite("SpeechEngineDisplay -- licences")
struct SpeechEngineDisplayLicenceTests {
    @Test("Licence list has five entries")
    func licenceCount() {
        #expect(SpeechEngineDisplay.licences.count == 5)
    }

    @Test("Parakeet licence is CC-BY-4.0")
    func parakeetLicence() {
        let entry = SpeechEngineDisplay.licences.first(where: { $0.name.contains("Parakeet") })
        #expect(entry?.licence == "CC-BY-4.0")
    }

    @Test("FluidAudio licence is Apache-2.0")
    func fluidAudioLicence() {
        let entry = SpeechEngineDisplay.licences.first(where: { $0.name == "FluidAudio" })
        #expect(entry?.licence == "Apache-2.0")
    }

    @Test("WhisperKit licence is MIT")
    func whisperKitLicence() {
        let entry = SpeechEngineDisplay.licences.first(where: { $0.name.contains("WhisperKit") })
        #expect(entry?.licence == "MIT")
    }
}
