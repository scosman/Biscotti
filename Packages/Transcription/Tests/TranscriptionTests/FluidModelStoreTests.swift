import Foundation
import Testing
@_spi(STTLab) @testable import Transcription

@Suite("FluidModelStore", .serialized)
struct FluidModelStoreTests {
    // MARK: - Helpers

    /// Creates a temporary directory to use as the model storage base.
    private static func makeTempBase() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("biscotti-fluid-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Removes the temporary base directory.
    private static func cleanup(_ base: URL) {
        try? FileManager.default.removeItem(at: base)
    }

    /// Returns the Cohere catalog entry (crashes if absent — test-only).
    private static var cohereModel: FluidModel {
        // swiftlint:disable:next force_unwrapping
        FluidModelCatalog.model(forMethodID: TranscriptionMethod.cohereNanoV1.id)!
    }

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
        let model = Self.cohereModel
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
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            #expect(FluidModelStore.isPresent(model) == false)
        }
    }

    @Test("isPresent returns false when directory exists but revision marker is missing")
    func notPresentWithoutRevision() throws {
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            let dir = FluidModelStore.directory(for: model)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            #expect(FluidModelStore.isPresent(model) == false)
        }
    }

    @Test("isPresent returns false when revision marker has wrong SHA")
    func notPresentWithWrongRevision() throws {
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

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
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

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
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = Self.cohereModel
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

    // MARK: - Delete

    @Test("delete removes the model directory")
    func deleteRemovesDirectory() throws {
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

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
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = FluidModelCatalog.all[0]
            // Should not throw.
            try FluidModelStore.delete(model)
        }
    }

    @Test("Cohere delete removes the q8 subfolder")
    func cohereDeleteRemovesSubfolder() throws {
        let base = try Self.makeTempBase()
        defer { Self.cleanup(base) }

        try ModelStorage.$overrideBase.withValue(base) {
            let model = Self.cohereModel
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

    // MARK: - Boosting directory (Phase 8)

    @Test("boostingDirectory returns nil for Parakeet Ultra — gate failed (2026-12-10)")
    func boostingDirectoryNilForParakeet() {
        let model = FluidModelCatalog.parakeetUltra
        let dir = FluidModelStore.boostingDirectory(for: model)
        #expect(dir == nil)
    }

    @Test("boostingDirectory returns nil for Cohere")
    func boostingDirectoryNilForCohere() {
        let model = Self.cohereModel
        let dir = FluidModelStore.boostingDirectory(for: model)
        #expect(dir == nil)
    }

    @Test("boostingDirectory returns a URL for a model with boosting fields")
    func boostingDirectoryWithBoostingFields() throws {
        // Test the boostingDirectory logic with a synthetic model that has boosting
        // fields set (the production catalog no longer has one after the gate failure).
        let model = FluidModel(
            id: "test-boost",
            family: .parakeetTDT,
            repo: "Test/test",
            folderName: "test",
            revision: "abc123",
            estimatedDownloadBytes: 100,
            languages: ["en"],
            asrVersion: .ultra,
            encoderPrecision: .int8,
            melChunkContext: nil,
            boostingRepo: "Test/test-ctc",
            boostingFolder: "test-ctc",
            boostingRevision: "def456"
        )
        let dir = FluidModelStore.boostingDirectory(for: model)
        #expect(dir != nil)
        #expect(try #require(dir?.path.contains("FluidInference")))
        #expect(try #require(dir?.path.hasSuffix("test-ctc")))
    }
}
