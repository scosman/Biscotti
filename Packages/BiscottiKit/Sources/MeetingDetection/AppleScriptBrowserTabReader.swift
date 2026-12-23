import AppKit
import Foundation

/// Reads a browser's tab addresses by asking the browser itself, through
/// `osascript`.
///
/// macOS asks the user once per browser whether Biscotti may control it;
/// until that is granted (or if it is refused) the read reports
/// `.unavailable`. The script runs in a child process so a browser that does
/// not answer can be abandoned after `timeout` without blocking the app.
public struct AppleScriptBrowserTabReader: BrowserTabReading {
    private static let timeout: TimeInterval = 4
    private static let osascript = URL(fileURLWithPath: "/usr/bin/osascript")

    public init() {}

    public func openTabs(inBrowser bundleID: String) async -> BrowserTabsResult {
        // The bundle ID goes into the script source, so accept only the
        // characters a bundle ID can have.
        guard Self.isBundleID(bundleID) else { return .unavailable }

        // `tell application id` would launch a browser that is not running.
        let isRunning = await MainActor.run {
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        }
        guard isRunning else { return .tabs([]) }

        guard let output = await Self.run(Self.script(forBrowser: bundleID)) else {
            return .unavailable
        }
        return .tabs(Self.addresses(inOutput: output))
    }

    static func isBundleID(_ value: String) -> Bool {
        !value.isEmpty && value.allSatisfy { character in
            character.isASCII && (character.isLetter || character.isNumber || character == "." || character == "-")
        }
    }

    /// One address per line. Safari and the Chromium-based browsers all
    /// expose `URL of tabs of windows`.
    static func script(forBrowser bundleID: String) -> String {
        // `is running` does not launch the app. Checking it again here
        // narrows the window in which a browser that quit after the caller's
        // check could be relaunched by the `tell`.
        """
        set output to ""
        if application id "\(bundleID)" is running then
            tell application id "\(bundleID)"
                repeat with browserWindow in windows
                    repeat with browserTab in tabs of browserWindow
                        try
                            set output to output & (URL of browserTab) & linefeed
                        end try
                    end repeat
                end repeat
            end tell
        end if
        return output
        """
    }

    static func addresses(inOutput output: String) -> [String] {
        output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "missing value" }
    }

    /// Runs the script and returns its output, or nil when it fails or
    /// takes longer than `timeout`.
    private static func run(_ script: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                let process = Process()
                process.executableURL = osascript
                process.arguments = ["-e", script]
                let output = Pipe()
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }

                let pid = process.processIdentifier
                let watchdog = DispatchWorkItem { kill(pid, SIGTERM) }
                DispatchQueue.global(qos: .utility).asyncAfter(
                    deadline: .now() + timeout, execute: watchdog
                )

                // Drain the pipe before waiting, so a long tab list cannot
                // fill it and stall the child.
                let data = output.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                watchdog.cancel()

                guard process.terminationStatus == 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: String(data: data, encoding: .utf8))
            }
        }
    }
}
