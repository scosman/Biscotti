import FluidAudio

/// Protocol for family-specific FluidAudio adapters.
///
/// Each model family (Parakeet TDT, Cohere) has its own FluidAudio API surface.
/// The adapter isolates that surface from the shared ``FluidSTT`` orchestration.
protocol FluidFamilyAdapter: Actor {
    func load(_ model: FluidModel) async throws
    func transcribe(_ samples: [Float]) async throws -> [FluidToken]
    func unload() async
}

/// Adapter for the Parakeet TDT model family (Ultra and v3).
///
/// Wraps FluidAudio's `AsrModels`/`AsrManager` with the Parakeet-specific
/// `TdtDecoderState` decoder. All other `ASRConfig` values stay at FluidAudio
/// 0.18.6 defaults (15 s windows, 4-way parallel chunks, seam repair and
/// timing realignment on).
actor ParakeetTDTAdapter: FluidFamilyAdapter {
    private var manager: AsrManager?

    func load(_ model: FluidModel) async throws {
        guard let version = model.asrVersion,
              let precision = model.encoderPrecision
        else {
            throw TranscriptionError.modelLoadFailed(
                "Invalid Parakeet TDT configuration for \(model.id)"
            )
        }

        let dir = FluidModelStore.directory(for: model)
        let models = try await AsrModels.load(
            from: dir,
            version: version,
            encoderPrecision: precision
        )

        let config = ASRConfig(melChunkContext: model.melChunkContext)
        let mgr = AsrManager(config: config)
        try await mgr.loadModels(models)
        manager = mgr
    }

    func transcribe(_ samples: [Float]) async throws -> [FluidToken] {
        guard let mgr = manager else {
            throw TranscriptionError.transcriptionFailed("Parakeet adapter not loaded")
        }

        var state = await TdtDecoderState.make(decoderLayers: mgr.decoderLayerCount)
        let result = try await mgr.transcribe(samples, decoderState: &state, language: nil)

        guard let timings = result.tokenTimings else {
            throw TranscriptionError.transcriptionFailed("No token timings from Parakeet")
        }

        return timings.map { timing in
            FluidToken(
                text: timing.token,
                start: timing.startTime,
                end: timing.endTime,
                confidence: timing.confidence
            )
        }
    }

    func unload() async {
        await manager?.cleanup()
        manager = nil
    }
}
