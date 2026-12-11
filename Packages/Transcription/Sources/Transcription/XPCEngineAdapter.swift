import Foundation

/// Adapts the `@objc` `TranscriberServiceProtocol` (XPC proxy) to the async
/// Swift `TranscriptionEngine` seam.
///
/// Decodes `Data` replies back to `TranscriptResult`, and maps XPC-specific
/// failures to `TranscriptionError.workerInterrupted` / `.workerUnavailable`.
///
/// The adapter does NOT own the `NSXPCConnection` lifecycle -- it receives
/// a proxy provider closure (the testable seam). The `Transcriber` actor
/// owns the connection and sets the `interruptionHandler`.
///
/// **Interruption handling** is the `Transcriber` actor's responsibility.
/// The adapter does not check or gate on the interrupted flag; it only
/// maps XPC-layer errors (connection codes) to the appropriate
/// `TranscriptionError` cases. The `Transcriber` checks the flag before
/// forwarding calls to the adapter and clears it after raising
/// `workerInterrupted`.
final class XPCEngineAdapter: TranscriptionEngine, @unchecked Sendable {
    private let proxyProvider: @Sendable () -> (any TranscriberServiceProtocol)?

    /// - Parameter proxyProvider: Returns the current XPC proxy, or nil if unavailable.
    init(
        proxyProvider: @escaping @Sendable () -> (any TranscriberServiceProtocol)?
    ) {
        self.proxyProvider = proxyProvider
    }

    // MARK: - TranscriptionEngine

    func ensureModelsDownloaded(
        components: Set<ModelComponent>,
        status _: @escaping @Sendable (String) -> Void,
        progress _: (@Sendable (Double) -> Void)?
    ) async throws {
        // Status and progress are NOT delivered through this call's reply
        // handler — a one-shot reply cannot stream intermediate updates.
        // Instead the worker pushes both back over the reverse
        // `TranscriberStatusReporting` channel, which the `Transcriber` actor
        // wires to the caller's closures before invoking this method. Here we
        // only await completion.
        let proxy = try requireProxy()
        let requestData = try encodeDownloadRequest(XPCDownloadRequest(components: components))

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            proxy.ensureModelsDownloaded(requestData: requestData) { error in
                if let error {
                    continuation.resume(throwing: self.mapError(error))
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func processAudio(
        micPath: String?,
        systemPath: String?,
        customVocabulary: [String],
        config: TranscriptionConfig
    ) async throws -> TranscriptResult {
        let proxy = try requireProxy()
        let request = XPCProcessRequest(
            micPath: micPath,
            systemPath: systemPath,
            customVocabulary: customVocabulary,
            config: config
        )
        let requestData = try encodeRequest(request)

        return try await withCheckedThrowingContinuation { continuation in
            proxy.processAudio(
                requestData: requestData
            ) { data, error in
                if let error {
                    continuation.resume(throwing: self.mapError(error))
                    return
                }
                guard let data else {
                    continuation.resume(
                        throwing: TranscriptionError.transcriptionFailed(
                            "XPC service returned nil data without an error"
                        )
                    )
                    return
                }
                do {
                    let result = try JSONDecoder().decode(TranscriptResult.self, from: data)
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(
                        throwing: TranscriptionError.transcriptionFailed(
                            "Failed to decode TranscriptResult from XPC: \(error.localizedDescription)"
                        )
                    )
                }
            }
        }
    }

    func unloadModels() async {
        guard let proxy = proxyProvider() else { return }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            proxy.unloadModels {
                continuation.resume()
            }
        }
    }

    func modelsPresent(components: Set<ModelComponent>) async -> Bool {
        // The XPC adapter delegates to the static disk check on
        // InProcessTranscriptionEngine. Model files live at a shared
        // filesystem path (ModelStorage), so the client process can
        // check without involving the XPC worker.
        let settings = MethodResolver.resolve(.current)
        for component in components
            where !InProcessTranscriptionEngine.componentPresent(component, settings: settings)
        {
            return false
        }
        return true
    }

    func deleteModels(_ components: Set<ModelComponent>) async throws {
        // Delete is a filesystem operation on the shared model cache.
        // No need to go through XPC — the client can remove files directly.
        // Unload via XPC first so the worker releases file handles.
        // ModelCache.delete takes each component's cache lock, so this waits
        // for any download of that component in progress in the worker.
        await unloadModels()
        let settings = MethodResolver.resolve(.current)
        let modelCache = ModelCache.live()
        for component in components.sorted(by: { $0.rawValue < $1.rawValue }) {
            switch component {
            case .whisper, .speakerID:
                try await modelCache.delete(.forComponent(component, settings: settings))
            case .cohere:
                try FluidModelStore.delete(FluidModelCatalog.cohereNano)
            case .parakeet:
                try FluidModelStore.delete(FluidModelCatalog.parakeetUltra)
            }
        }
    }

    func status() async -> ModelStatus {
        // The XPC adapter cannot directly query the worker's status machine.
        // Status is managed by the Transcriber actor that wraps this adapter.
        .ready
    }

    // MARK: - Private

    private func requireProxy() throws -> any TranscriberServiceProtocol {
        guard let proxy = proxyProvider() else {
            throw TranscriptionError.workerUnavailable
        }
        return proxy
    }

    private func encodeRequest(_ request: XPCProcessRequest) throws -> Data {
        do {
            return try JSONEncoder().encode(request)
        } catch {
            throw TranscriptionError.invalidInput(
                "Failed to encode XPCProcessRequest: \(error.localizedDescription)"
            )
        }
    }

    private func encodeDownloadRequest(_ request: XPCDownloadRequest) throws -> Data {
        do {
            return try JSONEncoder().encode(request)
        } catch {
            throw TranscriptionError.invalidInput(
                "Failed to encode XPCDownloadRequest: \(error.localizedDescription)"
            )
        }
    }

    /// Map XPC-layer errors to `TranscriptionError`.
    ///
    /// 1. A `TranscriptionError` (in-process) or one wrapped by the worker via
    ///    ``TranscriptionNSErrorBridge`` is returned as-is, detail string included.
    /// 2. Only specific `NSCocoaErrorDomain` codes produced by NSXPCConnection are
    ///    treated as connection-level failures:
    ///    - 4097 (`NSXPCConnectionInterrupted`): the worker was interrupted (crash/jetsam).
    ///    - 4099 (`NSXPCConnectionInvalid`): the connection is no longer valid.
    /// 3. Anything else (e.g. decoding failures) falls through to
    ///    `transcriptionFailed` so it is not misreported as a retriable interruption.
    private func mapError(_ error: Error) -> TranscriptionError {
        if let transcriptionError = error as? TranscriptionError {
            return transcriptionError
        }
        if let transcriptionError = TranscriptionNSErrorBridge.transcriptionError(from: error) {
            return transcriptionError
        }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            switch nsError.code {
            case 4097: // NSXPCConnectionInterrupted
                return .workerInterrupted
            case 4099: // NSXPCConnectionInvalid
                return .workerUnavailable
            default:
                break
            }
        }
        return .transcriptionFailed(error.localizedDescription)
    }
}
