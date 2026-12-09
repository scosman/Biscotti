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

    // MARK: - Directory layout

    @Test("directory(for:) uses FluidInference/<folderName> layout")
    func directoryLayout() {
        let model = FluidModelCatalog.all[0]
        let dir = FluidModelStore.directory(for: model)
        let path = dir.path
        #expect(path.contains("FluidInference"))
        #expect(path.hasSuffix(model.folderName))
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
}
