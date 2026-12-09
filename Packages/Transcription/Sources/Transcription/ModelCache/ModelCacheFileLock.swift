import Foundation
import os.log

/// An advisory, exclusive `flock` on a component's lock file in the model
/// cache, held around download, repair and delete so processes sharing the
/// cache (the app, its XPC worker, `voiceprint-cli`, ManualTestApp) never
/// delete each other's in-flight files.
///
/// `flock` locks belong to an open file description, so two acquisitions
/// conflict even within one process, and the kernel drops the lock if the
/// holder dies. Acquisition polls a non-blocking `flock` with `Task.sleep`
/// in between, so a waiter never blocks a cooperative-pool thread and stays
/// cancellable.
///
/// Lock files must never be deleted: a process that opens the path after an
/// unlink gets a new file and locks that, so two holders would run at once.
final class ModelCacheFileLock {
    private static let log = Logger(
        subsystem: "net.scosman.biscotti",
        category: "ModelCache"
    )

    private var descriptor: Int32?

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        release()
    }

    /// What to do when a non-blocking `flock` fails.
    enum LockFailureResponse: Equatable {
        /// Another holder has it (or a signal interrupted): wait and try again.
        case wait
        /// The file system does not support `flock` (e.g. a home folder on
        /// SMB/AFP): go on without the cross-process lock rather than fail
        /// every download, as downloads worked before the lock existed.
        case proceedUnlocked
        /// Anything else: give up.
        case fail
    }

    /// How ``acquire(_:pollInterval:)`` responds to `flock` failing with `errorNumber`.
    static func response(toLockError errorNumber: Int32) -> LockFailureResponse {
        switch errorNumber {
        case EWOULDBLOCK, EINTR:
            .wait
        case ENOTSUP, EOPNOTSUPP:
            .proceedUnlocked
        default:
            .fail
        }
    }

    /// Waits until the lock on `file` is free, then takes it.
    ///
    /// On a file system without `flock` support this logs and returns a
    /// holder that does not exclude anyone (see ``LockFailureResponse/proceedUnlocked``).
    ///
    /// - Parameter pollInterval: Time between attempts while another holder has it.
    /// - Throws: ``ModelCacheError/lockUnavailable(_:)`` if the lock file cannot
    ///   be opened or locked, or `CancellationError` if cancelled while waiting.
    static func acquire(_ file: URL, pollInterval: Duration) async throws -> ModelCacheFileLock {
        let descriptor = try openLockFile(file)
        var loggedWait = false
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let lockError = errno
            switch response(toLockError: lockError) {
            case .wait:
                break
            case .proceedUnlocked:
                log.error("File locks are not supported for \(file.path, privacy: .public) (\(String(cString: strerror(lockError)), privacy: .public)); continuing without the cross-process model cache lock")
                return ModelCacheFileLock(descriptor: descriptor)
            case .fail:
                close(descriptor)
                throw lockFailure("take", file: file, errorNumber: lockError)
            }
            if !loggedWait {
                log.info("Model cache is busy in another process or engine; waiting")
                loggedWait = true
            }
            do {
                try await Task.sleep(for: pollInterval)
            } catch {
                close(descriptor)
                throw error
            }
        }
        return ModelCacheFileLock(descriptor: descriptor)
    }

    /// Releases the lock. Safe to call more than once.
    func release() {
        guard let descriptor else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        self.descriptor = nil
    }

    private static func openLockFile(_ file: URL) throws -> Int32 {
        do {
            try FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(), withIntermediateDirectories: true
            )
        } catch {
            throw ModelCacheError.lockUnavailable(
                "Could not create the model cache lock folder: \(error.localizedDescription)"
            )
        }
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw lockFailure("open", file: file, errorNumber: errno)
        }
        return descriptor
    }

    private static func lockFailure(_ step: String, file: URL, errorNumber: Int32) -> ModelCacheError {
        .lockUnavailable(
            "Could not \(step) the model cache lock (\(file.lastPathComponent)): \(String(cString: strerror(errorNumber)))"
        )
    }
}
