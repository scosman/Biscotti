import Foundation
import os
import Testing
@_spi(STTLab) @testable import Transcription

// MARK: - Shared test helpers

/// Creates a temporary directory to use as the model storage base.
private func makeTempBase() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("biscotti-fluid-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// Removes the temporary base directory.
private func cleanupBase(_ base: URL) {
    try? FileManager.default.removeItem(at: base)
}

/// Returns the Cohere catalog entry (fatal if absent — test-only).
private var cohereTestModel: FluidModel {
    guard let model = FluidModelCatalog.model(
        forMethodID: TranscriptionMethod.cohereNanoV1.id
    ) else {
        fatalError("Cohere Nano must be in the catalog")
    }
    return model
}

@Suite("FluidModelStore", .serialized)
struct FluidModelStoreTests {
    // MARK: - Directory layout

    @Test("directory(for:) uses FluidInference/<folderName> layout for Parakeet")
    func directoryLayoutParakeet() {
        let model = FluidModelCatalog.all[0] // parakeet-ultra-v2
        let dir = FluidModelStore.directory(for: model)
        let path = dir.path
        #expect(path.contains("FluidInference"))
        #expect(path.hasSuffix(model.folderName))
    }

    @Test("directory(for:) for Cohere includes the q8 variant subfolder")
    func directoryLayoutCohere() {
        let model = cohereTestModel
        let dir = FluidModelStore.directory(for: model)
        let path = dir.path
        #expect(path.contains("FluidInference"))
        // folderName is "cohere-transcribe-2.0-nano/q8", so the directory
        // must end with that two-level path, not just the model name.
        #expect(path.hasSuffix("cohere-transcribe-2.0-nano/q8"))
        #expect(model.folderName == "cohere-transcribe-2.0-nano/q8")
    }

    // MARK: - Presence

    @Test("isPresent returns false when directory does not exist")
    func notPresentWhenMissing() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            #expect(FluidModelStore.isPresent(model) == false)
        }
    }

    @Test("isPresent returns false when directory exists but revision marker is missing")
    func notPresentWithoutRevision() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            #expect(FluidModelStore.isPresent(model) == false)
        }
    }

    @Test("isPresent returns false when revision marker has wrong SHA")
    func notPresentWithWrongRevision() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let revisionFile = dir.appendingPathComponent(".biscotti-revision")
            try "wrong-sha".write(to: revisionFile, atomically: true, encoding: .utf8)

            #expect(FluidModelStore.isPresent(model) == false)
        }
    }

    @Test("isPresent for a melChunkContext variant matches the base model")
    func presenceUnchangedByMelChunkContext() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let baseModel = FluidModelCatalog.all[0] // parakeet-ultra-v2
            let variant = baseModel.with(melChunkContext: true)

            // Both point to the same directory.
            let baseDir = FluidModelStore.directory(for: baseModel)
            let variantDir = FluidModelStore.directory(for: variant)
            #expect(baseDir == variantDir)

            // Neither is present before setup.
            #expect(FluidModelStore.isPresent(baseModel) == false)
            #expect(FluidModelStore.isPresent(variant) == false)

            // Create the directory with the correct revision marker.
            // (AsrModels.modelsExist returns false without real model files,
            // so isPresent still returns false, but the directory and marker
            // path are identical for both models — that's what this test covers.)
            try FileManager.default.createDirectory(
                at: baseDir, withIntermediateDirectories: true
            )
            let revisionFile = baseDir.appendingPathComponent(".biscotti-revision")
            try baseModel.revision.write(
                to: revisionFile, atomically: true, encoding: .utf8
            )

            // Both see the same marker.
            let storedRevision = try String(
                contentsOf: revisionFile, encoding: .utf8
            )
            #expect(storedRevision == baseModel.revision)
            #expect(storedRevision == variant.revision)
        }
    }

    @Test("Cohere isPresent checks the q8 subfolder, not the parent")
    func coherePresentChecksVariantSubfolder() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = cohereTestModel
            let dir = FluidModelStore.directory(for: model)

            // Create just the parent (cohere-transcribe-2.0-nano/) without q8/.
            let parentDir = dir.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: parentDir, withIntermediateDirectories: true
            )
            // isPresent requires the full q8/ directory.
            #expect(FluidModelStore.isPresent(model) == false)

            // Create the q8/ directory with marker but no model files.
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true
            )
            let revisionFile = dir.appendingPathComponent(".biscotti-revision")
            try model.revision.write(
                to: revisionFile, atomically: true, encoding: .utf8
            )
            // Still false (no model files), but marker IS found.
            #expect(FluidModelStore.isPresent(model) == false)

            // Verify the marker is at the q8 level (the dir returned by
            // directory(for:)), not the parent.
            let parentMarker = parentDir.appendingPathComponent(".biscotti-revision")
            #expect(!FileManager.default.fileExists(atPath: parentMarker.path))
            #expect(FileManager.default.fileExists(atPath: revisionFile.path))
        }
    }

    @Test("Cohere isPresent accepts the v5-only file set and requires cross_kv with v5")
    func coherePresentWithV5FileSet() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = cohereTestModel
            let dir = FluidModelStore.directory(for: model)
            func makeBundle(_ name: String) throws {
                try FileManager.default.createDirectory(
                    at: dir.appendingPathComponent("\(name).mlmodelc"), withIntermediateDirectories: true
                )
            }
            // The file set a download of the pinned revision writes (no v4 decoder).
            for bundle in ["cohere_encoder_v3", "cohere_decoder_cache_external_v5", "cohere_alignment_head"] {
                try makeBundle(bundle)
            }
            for file in [".biscotti-revision", "vocab.json", "alignment_tokenizer.json"] {
                try Data(model.revision.utf8).write(to: dir.appendingPathComponent(file))
            }

            // v5 decoder without its cross-attention K/V model is incomplete.
            #expect(FluidModelStore.isPresent(model) == false)
            try makeBundle("cohere_cross_kv")
            #expect(FluidModelStore.isPresent(model) == true)
        }
    }

    // MARK: - Delete

    @Test("delete removes the model directory")
    func deleteRemovesDirectory() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            // Write a marker so we can verify the whole tree is gone.
            let marker = dir.appendingPathComponent(".biscotti-revision")
            try "test".write(to: marker, atomically: true, encoding: .utf8)

            #expect(FileManager.default.fileExists(atPath: dir.path))
            try FluidModelStore.delete(model)
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
    }

    @Test("delete is a no-op when directory does not exist")
    func deleteNoopWhenMissing() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            // Should not throw.
            try FluidModelStore.delete(model)
        }
    }

    @Test("Cohere delete removes the q8 subfolder")
    func cohereDeleteRemovesSubfolder() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = cohereTestModel
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true
            )
            let marker = dir.appendingPathComponent(".biscotti-revision")
            try "test".write(to: marker, atomically: true, encoding: .utf8)

            #expect(FileManager.default.fileExists(atPath: dir.path))
            try FluidModelStore.delete(model)
            // The q8/ directory is gone.
            #expect(!FileManager.default.fileExists(atPath: dir.path))
        }
    }

    // MARK: - Boosting directory and presence

    @Test("boostingDirectory returns a URL for Parakeet Ultra (vocabulary re-enabled)")
    func boostingDirectoryForParakeet() {
        let model = FluidModelCatalog.parakeetUltra
        let dir = FluidModelStore.boostingDirectory(for: model)
        #expect(dir != nil)
        #expect(dir?.path.hasSuffix("parakeet-ctc-110m-coreml") == true)
    }

    @Test("boostingDirectory returns nil for Cohere")
    func boostingDirectoryNilForCohere() {
        let model = cohereTestModel
        let dir = FluidModelStore.boostingDirectory(for: model)
        #expect(dir == nil)
    }

    @Test("isPresent is decoupled from CTC — Parakeet present without CTC model")
    func isPresentDecoupledFromCTC() throws {
        // This test verifies the decoupling *path*, not the full positive case:
        // without real model files neither `isPresent` nor `boostingModelPresent`
        // can return true (AsrModels.modelsExist / CtcModels.modelsExist need
        // actual .mlmodelc bundles). What it *does* prove is that having boosting
        // fields set on the catalog entry doesn't cause isPresent to crash or
        // return a spurious result when the CTC directory is absent — the old
        // coupled check would have required CTC presence for isPresent to pass.
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.parakeetUltra
            #expect(FluidModelStore.isPresent(model) == false)
            #expect(FluidModelStore.boostingModelPresent(model) == false)
        }
    }

    @Test("boostingModelPresent returns false when directory is missing")
    func boostingModelPresentMissing() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.parakeetUltra
            #expect(FluidModelStore.boostingModelPresent(model) == false)
        }
    }

    @Test("boostingModelPresent returns false when revision marker is missing")
    func boostingModelPresentNoRevision() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.parakeetUltra
            guard let boostDir = FluidModelStore.boostingDirectory(for: model) else {
                Issue.record("Expected boosting directory")
                return
            }
            try FileManager.default.createDirectory(
                at: boostDir, withIntermediateDirectories: true
            )
            #expect(FluidModelStore.boostingModelPresent(model) == false)
        }
    }

    @Test("delete removes the boosting directory along with primary")
    func deleteRemovesBoosting() throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.parakeetUltra
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let boostDir = FluidModelStore.boostingDirectory(for: model) {
                try FileManager.default.createDirectory(
                    at: boostDir, withIntermediateDirectories: true
                )
                #expect(FileManager.default.fileExists(atPath: boostDir.path))
                try FluidModelStore.delete(model)
                #expect(!FileManager.default.fileExists(atPath: boostDir.path))
            }
        }
    }

    @Test("primaryProgressWeight accounts for CTC")
    func primaryProgressWeight() {
        let model = FluidModelCatalog.parakeetUltra
        let weight = FluidModelStore.primaryProgressWeight(for: model)
        // 650M / (650M + 100M) ~= 0.8667
        #expect(weight > 0.85)
        #expect(weight < 0.9)
    }

    @Test("primaryProgressWeight is 1.0 for non-boosting models")
    func primaryProgressWeightNoBoosting() {
        let model = FluidModelCatalog.cohereNano
        let weight = FluidModelStore.primaryProgressWeight(for: model)
        #expect(weight == 1.0)
    }
}

/// CTC upgrade path tests (functional spec §4.7, §6.2).
///
/// Verifies the decision logic for the CTC boosting model lifecycle:
/// - Non-boosting model (Cohere) → no-op.
/// - Parakeet + CTC missing → `ensureBoostingModel` invokes the download.
/// - Download failure → `loadBoostingModels` returns nil (job runs unboosted).
///
/// The CTC-already-present skip path (`boostingModelPresent` → true) needs real
/// `.mlmodelc` bundles on disk (`CtcModels.modelsExist`), so it cannot be faked
/// in a unit test. That path is covered by the `tx_fluid_parakeet_vocab` manual
/// test step, which runs with real models on hardware.
///
/// Likewise, the loaded-model success path (`CtcModels.load` → non-nil)
/// requires real model files; it is covered by `tx_fluid_parakeet_vocab` +
/// `tx_fluid_parakeet_vocab_ok`.
@Suite("FluidModelStore CTC upgrade path", .serialized)
struct FluidModelStoreCTCTests {
    @Test("loadBoostingModels returns nil for non-boosting model (Cohere)")
    func loadBoostingModelsNilForCohere() async throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        await ModelStorage.$overrideBase.withValue(base) {
            let result = await FluidModelStore.loadBoostingModels(
                cohereTestModel, status: { _ in }
            )
            #expect(result == nil)
        }
    }

    @Test("loadBoostingModels returns nil when CTC download fails (§4.7)")
    func loadBoostingModelsNilOnDownloadFailure() async throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        // The override makes ensureBoostingModel throw, simulating a download
        // failure (offline, disk full, etc.). loadBoostingModels must catch it
        // and return nil — the job continues unboosted.
        let failingDownload: @Sendable (FluidModel) async throws -> Void = { _ in
            throw TranscriptionError.downloadFailed("simulated CTC download failure")
        }

        await ModelStorage.$overrideBase.withValue(base) {
            await FluidModelStore.$_boostingDownloadOverride.withValue(failingDownload) {
                let result = await FluidModelStore.loadBoostingModels(
                    FluidModelCatalog.parakeetUltra, status: { _ in }
                )
                #expect(result == nil, "loadBoostingModels must return nil on CTC download failure")
            }
        }
    }

    @Test("ensureBoostingModel invokes download when CTC is missing")
    func ensureBoostingModelInvokesDownload() async throws {
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        // Record whether the download seam was called and which model was passed.
        let called = OSAllocatedUnfairLock(initialState: false)
        let recordedID = OSAllocatedUnfairLock(initialState: "")
        let recordingDownload: @Sendable (FluidModel) async throws -> Void = { model in
            called.withLock { $0 = true }
            recordedID.withLock { $0 = model.id }
        }

        try await ModelStorage.$overrideBase.withValue(base) {
            try await FluidModelStore.$_boostingDownloadOverride.withValue(recordingDownload) {
                try await FluidModelStore.ensureBoostingModel(FluidModelCatalog.parakeetUltra)
            }
        }

        #expect(called.withLock { $0 } == true, "ensureBoostingModel must invoke download when CTC is absent")
        #expect(recordedID.withLock { $0 } == FluidModelCatalog.parakeetUltra.id)
    }

    @Test("ensureBoostingModel is a no-op for non-boosting model")
    func ensureBoostingModelNoOpForCohere() async throws {
        // Cohere has no boosting fields; ensureBoostingModel should return
        // immediately without throwing.
        let base = try makeTempBase()
        defer { cleanupBase(base) }

        try await ModelStorage.$overrideBase.withValue(base) {
            try await FluidModelStore.ensureBoostingModel(cohereTestModel)
        }
    }
}
