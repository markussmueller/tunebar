// Drives the app's real save path without its window: the same model, the same
// hand-off to the helper, the real Music. For live checks of song-change cases.
//
//   swift run --scratch-path /private/tmp/tunebar-tests TuneBarProbe <mode> <targets> [json]
//
//   now    save the playing song at once
//   end    wait until the playing song has about a second left, then save it
//   stale  remember the playing song, wait until Music plays another, then save the remembered one
//   track  save the song given as JSON ({id,name,artist,album,duration,playlistID}), whatever plays
//
// targets: favorites, month or favorites,month. Run it from the repository root.
import Foundation
@testable import TuneBarCore

@MainActor
func musicNow() -> (id: String, position: Double, duration: Double)? {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", "tell application \"Music\" to return (persistent ID of current track) & \"|\" & (player position as text) & \"|\" & ((duration of current track) as text)"]
    process.standardOutput = output
    process.standardError = Pipe()
    guard (try? process.run()) != nil else { return nil }
    process.waitUntilExit()
    let parts = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        .trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|").map { $0.replacingOccurrences(of: ",", with: ".") }
    guard parts.count == 3, let position = Double(parts[1]), let duration = Double(parts[2]) else { return nil }
    return (parts[0], position, duration)
}

@MainActor
func waitUntil(_ limit: TimeInterval, _ condition: () -> Bool) async -> Bool {
    let deadline = Date.now.addingTimeInterval(limit)
    while Date.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return condition()
}

@MainActor
func run() async -> Int32 {
    let arguments = CommandLine.arguments
    guard arguments.count >= 3, ["now", "end", "stale", "track"].contains(arguments[1]) else {
        print("usage: TuneBarProbe now|end|stale|track favorites,month [track-json]")
        return 2
    }
    let mode = arguments[1]
    let targets = arguments[2].split(separator: ",").map(String.init)
    let script = URL(fileURLWithPath: "Resources/MusicBridge.js")
    guard FileManager.default.fileExists(atPath: script.path) else { print("Run from the repository root."); return 2 }

    let suite = "TuneBarProbe.\(UUID())"
    guard let defaults = UserDefaults(suiteName: suite) else { return 2 }
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    defaults.set(false, forKey: "showToasts")
    // The installed app's own settings: TUNEBAR_BUNDLE_ID names it when it is not the default.
    let installed = UserDefaults(suiteName: ProcessInfo.processInfo.environment["TUNEBAR_BUNDLE_ID"] ?? "io.github.markussmueller.TuneBar")
    for key in ["favoritesID", "favoritesName"] {
        if let value = installed?.string(forKey: key) { defaults.set(value, forKey: key) }
    }

    let model = TuneBarModel(bridge: MusicBridge(script: script), writeBridge: MusicBridge(script: script),
                             defaults: defaults, monitor: false)
    model.refresh()
    guard await waitUntil(30, { model.snapshot?.track != nil || model.isError }), var snapshot = model.snapshot,
          let playing = snapshot.track else {
        print("No song could be read: \(model.message ?? "nothing is playing")")
        return 1
    }
    print("Music plays: “\(playing.name)” by \(playing.artist) [\(playing.id)]")

    switch mode {
    case "end":
        print("Waiting for its last second…")
        var aimed = false
        while let now = musicNow(), now.id == playing.id {
            let remaining = now.duration - now.position
            if remaining <= 1.3 { aimed = true; print("Clicking with about \(String(format: "%.1f", remaining)) s left"); break }
            // Sleep straight to one second before the end; asking Music takes time itself.
            try? await Task.sleep(for: .milliseconds(Int((remaining > 6 ? 3 : remaining - 1.0) * 1000)))
        }
        if !aimed { print("The song ended before the click: this run checks a click right after the change") }
    case "stale":
        print("Waiting until Music plays another song…")
        while let now = musicNow(), now.id == playing.id { try? await Task.sleep(for: .milliseconds(300)) }
        if let now = musicNow() { print("Music moved on (playing ID \(now.id)); clicking for the remembered song") }
    case "track":
        guard arguments.count >= 4, let track = try? JSONDecoder().decode(MusicTrack.self, from: Data(arguments[3].utf8)) else {
            print("track mode needs the song as JSON"); return 2
        }
        // The panel showed this song; Music is somewhere else by now.
        snapshot = BridgeResponse(ok: true, running: true, playerState: snapshot.playerState, track: track,
            favorites: snapshot.favorites?.withMembership(nil), month: snapshot.month?.withMembership(nil),
            created: nil, results: nil, error: nil, code: nil)
        model.snapshot = snapshot
        print("Clicking for: “\(track.name)” by \(track.artist) [\(track.id)]")
    default: break
    }

    let clicked = model.snapshot?.track
    let started = Date.now
    guard model.save(to: targets) else { print("The save was not accepted: \(model.message ?? "?")"); return 1 }
    _ = await waitUntil(170) { !model.busy }
    print("Result after \(String(format: "%.1f", Date.now.timeIntervalSince(started))) s (\(model.isError ? "FAILED" : "ok")):")
    print((model.message ?? "no message").split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
    _ = await waitUntil(10) { !model.refreshing }
    if let now = model.snapshot?.track, let clicked {
        print("Music plays now: “\(now.name)”" + (now == clicked ? " (the saved song)" : " (another song than the saved one)"))
    }
    return model.isError ? 1 : 0
}

exit(await run())
