import FluidAudio
import Foundation
import os.log

/// Entry point for Fluid transcription: downloads (if needed), loads, decodes,
/// and unloads a Fluid model. Each call is a standalone job; the model is
/// released immediately after decoding.
///
/// The adapter dispatch and FluidAudio calls are filled in during phase 2.
/// Phase 1 provides the warm-up path and the method signature.
@_spi(STTLab)
public enum FluidSTT {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "FluidSTT"
    )

    /// Transcribe 16 kHz mono samples with a specific Fluid model.
    ///
    /// Downloads the model if it is not already on disk.
    public static func transcribe(
        samples _: [Float],
        model _: FluidModel,
        status _: @escaping @Sendable (String) -> Void
    ) async throws -> FluidTranscript {
        // Phase 2: full implementation with adapter dispatch, word building,
        // segmenting, language labelling.
        throw TranscriptionError.engineUnavailable(
            "Fluid transcription is not yet implemented (phase 2)"
        )
    }

    /// Load and immediately unload a model so the Neural Engine compile is cached.
    static func warmUp(_ model: FluidModel) async throws {
        log.info("Warm-up: loading \(model.id)")
        switch model.family {
        case .parakeetTDT:
            guard let version = model.asrVersion,
                  let precision = model.encoderPrecision
            else { return }
            let dir = FluidModelStore.directory(for: model)
            let models = try await AsrModels.load(
                from: dir,
                version: version,
                encoderPrecision: precision
            )
            let manager = AsrManager()
            try await manager.loadModels(models)
            await manager.cleanup()
        case .cohere:
            break // Stage 3
        }
        log.info("Warm-up: unloaded \(model.id)")
    }
}
