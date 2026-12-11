import AppKit

@MainActor
protocol MusicBridging: AnyObject {
    func execute(_ request: BridgeRequest) async throws -> BridgeResponse
}

/// A small, bounded child process keeps Apple Events and permission prompts off
/// the UI thread. Arguments are passed directly; no shell interprets song names.
@MainActor
final class MusicBridge: MusicBridging {
    private var process: Process?
    private var timeout: Task<Void, Never>?
    private let scriptOverride: URL?

    /// `script` replaces the bundled helper (tests and the probe tool).
    init(script: URL? = nil) { scriptOverride = script }

    func execute(_ request: BridgeRequest) async throws -> BridgeResponse {
        guard process == nil else { throw TuneBarError(message: "Another Music action is still running.") }
        guard let script = scriptOverride ?? Bundle.main.url(forResource: "MusicBridge", withExtension: "js") else {
            throw TuneBarError(message: "The Music helper is missing. Rebuild or reinstall TuneBar.")
        }
        let argument = try request.argument()
        let child = Process()
        let output = Pipe()
        let errors = Pipe()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        child.arguments = ["-l", "JavaScript", script.path, argument]
        child.standardOutput = output
        child.standardError = errors
        return try await withCheckedThrowingContinuation { continuation in
            child.terminationHandler = { terminated in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                let errorData = errors.fileHandleForReading.readDataToEndOfFile()
                let status = terminated.terminationStatus
                Task { @MainActor in
                    self.timeout?.cancel()
                    self.timeout = nil
                    self.process = nil
                    if status == 0 {
                        do {
                            continuation.resume(returning: try JSONDecoder().decode(BridgeResponse.self, from: data))
                        } catch {
                            continuation.resume(throwing: TuneBarError(message: "Music returned an unreadable response. Refresh before trying again."))
                        }
                    } else {
                        let details = String(decoding: errorData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        continuation.resume(throwing: TuneBarError(message: details.isEmpty
                            ? "Music did not finish the action. Refresh to check the playlists before retrying."
                            : String(details.prefix(600))))
                    }
                }
            }
            do {
                try child.run()
                process = child
                timeout = Task { @MainActor in
                    // A save can wait 90 seconds for Music's cloud import;
                    // leave time for both playlist writes and verification.
                    // The current-song read is tiny: a Music that does not
                    // answer it must not hold a clicked save back for long.
                    let timeoutSeconds = switch request.command {
                    case "add": 150
                    case "nowPlaying": 20
                    default: 45
                    }
                    do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
                    guard child.isRunning else { return }
                    child.terminate()
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if child.isRunning { kill(child.processIdentifier, SIGKILL) }
                }
            } catch {
                child.terminationHandler = nil
                continuation.resume(throwing: error)
            }
        }
    }
}
