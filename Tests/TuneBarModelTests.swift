import Foundation
import Testing
@testable import TuneBarCore

private let song = MusicTrack(id: "stream-a", name: "Selected song", artist: "Artist", album: "Album", duration: 120)
private let nextSong = MusicTrack(id: "stream-b", name: "Next song", artist: "Artist", album: "Album", duration: 130)

private func response(track: MusicTrack? = song, full: Bool = true, results: [SaveResult]? = nil) -> BridgeResponse {
    BridgeResponse(ok: true, running: true, playerState: "playing", track: track,
        favorites: full ? MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: false) : nil,
        month: full ? MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false) : nil,
        created: nil, results: results, error: nil, code: nil)
}

private func result(_ target: String, _ status: String = "added") -> SaveResult {
    SaveResult(target: target, name: target == "month" ? "October 2026" : "Favorites",
               status: status, message: status == "failed" ? "Music rejected the write." : nil)
}

/// Music's helper under test control. Like the real pair of helpers, it runs
/// at most one read and one write at a time, and a read may overlap a write.
@MainActor
private final class ControlledBridge: MusicBridging {
    var requests: [BridgeRequest] = []
    private var pending: [(request: BridgeRequest, continuation: CheckedContinuation<BridgeResponse, any Error>)] = []
    /// The oldest request still waiting for its answer.
    var continuation: BridgeRequest? { pending.first?.request }
    var pendingCommands: [String] { pending.map(\.request.command) }

    private static func isWrite(_ command: String) -> Bool { command == "add" || command.hasPrefix("ensure") }

    func execute(_ request: BridgeRequest) async throws -> BridgeResponse {
        let write = Self.isWrite(request.command)
        #expect(!pending.contains { Self.isWrite($0.request.command) == write },
                "Only one read and one write may run at a time")
        requests.append(request)
        return try await withCheckedThrowingContinuation { pending.append((request, $0)) }
    }
    private func take(_ command: String?) -> CheckedContinuation<BridgeResponse, any Error>? {
        guard let index = pending.firstIndex(where: { command == nil || $0.request.command == command }) else { return nil }
        return pending.remove(at: index).continuation
    }
    func finish(_ response: BridgeResponse, command: String? = nil) {
        take(command)?.resume(returning: response)
    }
    func fail(command: String? = nil) {
        take(command)?.resume(throwing: TuneBarError(message: "Read failed"))
    }
}

@MainActor
private func waitFor(_ predicate: () -> Bool) async throws {
    for _ in 0..<10_000 {
        if predicate() { return }
        await Task.yield()
    }
    throw TuneBarError(message: "Test operation did not reach its expected state.")
}

@MainActor
private func readyModel() async throws -> (TuneBarModel, ControlledBridge, UserDefaults) {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    let bridge = ControlledBridge()
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false }, currentMonth: { "October 2026" })
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    return (model, bridge, defaults)
}

@Test @MainActor func cachedMenusOpenWithoutNewReadsOrDisabledButtons() async throws {
    let (model, bridge, _) = try await readyModel()
    let first = UUID(), second = UUID()
    model.menuOpened(first)
    model.menuClosed(first)
    model.menuOpened(second)
    #expect(model.canSave)
    #expect(model.snapshot?.track == song)
    #expect(!model.busy)
    #expect(!model.refreshing)
    #expect(bridge.requests.count == 1)
    model.menuClosed(second)
}

@Test @MainActor func clickDoesNotWaitForARunningReadAndSurvivesClosingMenu() async throws {
    let (model, bridge, _) = try await readyModel()
    let viewID = UUID()
    model.menuOpened(viewID)
    model.refresh()
    try await waitFor { bridge.requests.count == 2 }
    #expect(model.canSave, "Background reads must not disable cached save buttons")
    var receipts: [SaveReceipt] = []
    model.onCompletion = { receipts.append($0) }
    #expect(model.save(to: ["favorites", "month"]), "An accepted save permits immediate menu dismissal")
    #expect(!model.save(to: ["favorites"]), "A second click must not enqueue another save")
    model.menuClosed(viewID)
    #expect(model.busy)
    // The save goes out at once, beside the read that is still running.
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.pendingCommands == ["snapshot", "add"])
    #expect(bridge.requests[2].track == song, "The save keeps the song the user clicked")
    // Music has moved on: the header follows while the save still runs.
    bridge.finish(response(track: nextSong), command: "snapshot")
    try await waitFor { model.snapshot?.track == nextSong }
    #expect(model.busy)
    #expect(model.message?.contains("Selected song") == true)
    bridge.finish(response(results: [result("favorites"), result("month")]), command: "add")
    try await waitFor { receipts.count == 1 && bridge.requests.count == 4 }
    #expect(!model.busy, "Completion cannot wait for the follow-up read")
    #expect(receipts[0].title == "Saved to both playlists")
    #expect(receipts[0].track == song, "The result names the song that was saved")
    #expect(model.message?.contains("“Selected song”") == true)
    #expect(model.snapshot?.track == nextSong)
    #expect(model.snapshot?.favorites?.contains == false, "Do not mark the new track as saved")
    #expect(bridge.requests[3].command == "nowPlaying")
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { !model.refreshing }
    #expect(model.message?.contains("“Selected song”") == true, "The result stays until the menu has shown it")
}

@Test @MainActor func successfulSaveUpdatesMembershipBeforeReadAndPreservesReceiptOnReadFailure() async throws {
    let (model, bridge, _) = try await readyModel()
    var completed = false
    model.onCompletion = { _ in completed = true }
    model.save(to: ["favorites", "month"])
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(response(results: [result("favorites"), result("month", "alreadyPresent")]))
    try await waitFor { bridge.requests.count == 3 }
    #expect(completed)
    #expect(model.snapshot?.favorites?.contains == true)
    #expect(model.snapshot?.month?.contains == true)
    #expect(model.canSave)
    bridge.fail()
    try await waitFor { !model.refreshing }
    #expect(model.isError == false)
    #expect(model.message?.contains("Added to Favorites") == true)
    #expect(model.snapshot?.track == song)
}

@Test @MainActor func concurrentRefreshesCoalesceAndASaveStartsAtOnce() async throws {
    let (model, bridge, _) = try await readyModel()
    model.refresh()
    try await waitFor { bridge.requests.count == 2 }
    for _ in 0..<20 { model.refresh() }
    model.save(to: ["favorites"])
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests[2].command == "add")
    bridge.finish(response(), command: "snapshot")
    // Twenty more refresh requests are one more read.
    try await waitFor { bridge.requests.count == 4 }
    #expect(bridge.requests[3].command == "snapshot")
    bridge.finish(response(results: [result("favorites")]), command: "add")
    try await waitFor { !model.busy }
    #expect(model.snapshot?.favorites?.contains == true)
    // That read started before the save finished: its "not added" is out of
    // date and must not replace the saved state. The playlists are read again.
    bridge.finish(response(), command: "snapshot")
    try await waitFor { bridge.requests.count == 5 }
    #expect(model.snapshot?.favorites?.contains == true)
    #expect(bridge.requests[4].command == "snapshot")
    bridge.finish(BridgeResponse(ok: true, running: true, playerState: "playing", track: song,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: true),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil))
    try await waitFor { !model.refreshing }
    await Task.yield()
    #expect(bridge.requests.count == 5)
    #expect(model.snapshot?.favorites?.contains == true)
}

@Test @MainActor func partialFailureIsReportedAndOnlyConfirmedDestinationMarked() async throws {
    let (model, bridge, _) = try await readyModel()
    var receipt: SaveReceipt?
    model.onCompletion = { receipt = $0 }
    model.save(to: ["favorites", "month"])
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(response(results: [result("favorites"), result("month", "failed")]))
    try await waitFor { bridge.requests.count == 3 }
    #expect(receipt?.isError == true)
    #expect(receipt?.title == "Saved to 1 of 2 playlists")
    #expect(model.snapshot?.favorites?.contains == true)
    #expect(model.snapshot?.month?.contains == false)
    #expect(model.completionSymbol == "exclamationmark.circle")
    // A failed save is followed by a full playlist read, so the rows show what
    // is really in the playlists before a retry.
    #expect(bridge.requests.last?.command == "snapshot")
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    #expect(model.isError)
    #expect(model.message?.contains("Music rejected the write.") == true)
}

@Test @MainActor func toastPreferenceDoesNotAffectSavingOrReceipt() async throws {
    let (model, bridge, defaults) = try await readyModel()
    var called = false
    model.onCompletion = { _ in called = true }
    model.setShowToasts(false)
    model.save(to: ["favorites"])
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(response(results: [result("favorites", "alreadyPresent")]))
    try await waitFor { bridge.requests.count == 3 }
    #expect(!called)
    #expect(!defaults.bool(forKey: "showToasts"))
    #expect(model.message?.contains("Already in Favorites") == true)
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

@Test func malformedDestinationReceiptsCannotProduceSuccess() {
    #expect(throws: TuneBarError.self) {
        try SaveReceipt(track: song, results: [result("favorites"), result("favorites")], targets: ["favorites", "month"])
    }
    #expect(throws: TuneBarError.self) {
        try SaveReceipt(track: song, results: [], targets: ["favorites"])
    }
}

@Test @MainActor func hiddenSongChangesDeferPlaylistChecksUntilMenuOpens() async throws {
    let (model, bridge, _) = try await readyModel()
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].command == "nowPlaying")
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { !model.refreshing }
    await Task.yield()
    #expect(bridge.requests.count == 2, "Hidden playback changes must not scan playlists")
    #expect(model.snapshot?.track == nextSong)
    #expect(model.snapshot?.favorites?.contains == nil)
    let viewID = UUID()
    model.menuOpened(viewID)
    #expect(model.canSave, "The newly cached song should be usable immediately")
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests[2].command == "snapshot")
    bridge.finish(response(track: nextSong))
    try await waitFor { !model.refreshing }
    model.menuClosed(viewID)
}

@Test func trackChangeInvalidatesMembershipAndMonthResultsDoNotCrossRollover() {
    let changed = response(track: nextSong, full: false).mergingPlaylists(from: response(), sameTrack: false)
    #expect(changed.favorites?.contains == nil)
    #expect(changed.month?.contains == nil)
    let november = response().withMonth(MusicPlaylist(id: "n", name: "November 2026", exists: true, contains: false))
    let applied = november.applying([result("month")], monthName: "October 2026")
    #expect(applied.month?.name == "November 2026")
    #expect(applied.month?.contains == false)
}

@Test @MainActor func resultStaysUntilTheMenuHasShownItOnce() async throws {
    let (model, bridge, _) = try await readyModel()
    model.save(to: ["favorites", "month"])
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(response(results: [result("favorites"), result("month")]))
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
    // Another song plays before the user looks: the result is still there and
    // names the song it belongs to.
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 4 }
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { !model.refreshing }
    #expect(model.snapshot?.track == nextSong)
    #expect(model.message?.contains("“Selected song”") == true)
    #expect(model.message?.contains("Added to Favorites.") == true)
    // Seen once, it is gone the next time.
    let viewID = UUID()
    model.menuOpened(viewID)
    #expect(model.message?.contains("“Selected song”") == true)
    try await waitFor { bridge.requests.count == 5 }
    bridge.finish(response(track: nextSong))
    try await waitFor { !model.refreshing }
    model.menuClosed(viewID)
    #expect(model.message == nil)
    #expect(!model.isError)
}

@Test @MainActor func resultShownWhileTheMenuIsOpenClearsWhenItCloses() async throws {
    let (model, bridge, _) = try await readyModel()
    let viewID = UUID()
    model.menuOpened(viewID)
    model.save(to: ["month"])
    try await waitFor { bridge.requests.count == 2 }
    #expect(model.message?.contains("Saving “Selected song”") == true)
    bridge.finish(response(results: [result("month", "failed")]))
    try await waitFor { !model.busy }
    #expect(model.isError)
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests[2].command == "snapshot", "An open menu re-reads the playlists after a save")
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    #expect(model.message?.contains("Music rejected the write.") == true)
    model.menuClosed(viewID)
    #expect(model.message == nil)
}

@Test @MainActor func closingTheMenuAtTheClickDoesNotDropTheResult() async throws {
    let (model, bridge, _) = try await readyModel()
    let viewID = UUID()
    model.menuOpened(viewID)
    model.save(to: ["month"])
    model.menuClosed(viewID) // the menu dismisses itself on a save
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(response(results: [result("month")]))
    try await waitFor { !model.busy }
    model.menuClosed(viewID) // a late disappearance callback
    #expect(model.message?.contains("Added to October 2026.") == true)
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func clickWhileTheMenuStillOpensSavesTheSongThatPlays() async throws {
    let (model, bridge, _) = try await readyModel()
    model.freshFor = 0 // the cached song is older than "just read"
    // The cache still shows the previous song; the menu opens and asks Music.
    let viewID = UUID()
    model.menuOpened(viewID)
    try await waitFor { bridge.requests.count == 2 }
    // ⌘B before the answer is there.
    #expect(model.save(to: ["favorites", "month"]))
    model.menuClosed(viewID)
    #expect(model.busy)
    await Task.yield()
    #expect(bridge.requests.count == 2, "The save waits for the song to be confirmed")
    bridge.finish(response(track: nextSong))
    try await waitFor { bridge.requests.last?.command == "add" }
    #expect(bridge.requests.last?.track == nextSong, "The song that plays is saved, not the cached one")
    #expect(model.message?.contains("Saving “Next song”") == true)
    bridge.finish(response(track: nextSong, results: [result("favorites"), result("month")]), command: "add")
    try await waitFor { !model.busy }
    #expect(model.message?.contains("“Next song”") == true)
    #expect(model.snapshot?.favorites?.contains == true)
    try await waitFor { bridge.pendingCommands == ["nowPlaying"] }
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func clickWhileTheMenuStillOpensIsNotLostWhenMusicDoesNotAnswer() async throws {
    let (model, bridge, _) = try await readyModel()
    model.freshFor = 0 // the cached song is older than "just read"
    let viewID = UUID()
    model.menuOpened(viewID)
    try await waitFor { bridge.requests.count == 2 }
    #expect(model.save(to: ["month"]))
    bridge.fail()
    try await waitFor { bridge.requests.last?.command == "add" }
    #expect(bridge.requests.last?.track == song, "The song on screen is saved when it cannot be confirmed")
    bridge.finish(response(results: [result("month")]), command: "add")
    try await waitFor { !model.busy }
    #expect(model.isError == false)
    try await waitFor { bridge.pendingCommands == ["snapshot"] }
    bridge.finish(response())
    try await waitFor { !model.refreshing }
}

@Test @MainActor func clickWhileTheMenuStillOpensSaysSoWhenNothingPlays() async throws {
    let (model, bridge, _) = try await readyModel()
    model.freshFor = 0 // the cached song is older than "just read"
    let viewID = UUID()
    model.menuOpened(viewID)
    try await waitFor { bridge.requests.count == 2 }
    #expect(model.save(to: ["month"]))
    bridge.finish(BridgeResponse(ok: true, running: true, playerState: "stopped", track: nil,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: false),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil))
    try await waitFor { !model.busy }
    #expect(model.isError)
    #expect(model.message == "No song is playing in Music, so nothing was saved.")
    #expect(!bridge.requests.contains { $0.command == "add" })
    try await waitFor { !model.refreshing }
}

@Test @MainActor func fastSkippingWithTheMenuOpenEndsOnTheSongThatPlays() async throws {
    let (model, bridge, _) = try await readyModel()
    let viewID = UUID()
    model.menuOpened(viewID)
    let third = MusicTrack(id: "stream-c", name: "Third song", artist: "Artist", album: "Album", duration: 140)
    // Three changes arrive while one read is on its way.
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    model.refreshPlayback()
    model.refreshPlayback()
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { bridge.requests.count == 3 }
    #expect(model.snapshot?.track == nextSong)
    #expect(model.snapshot?.favorites?.contains == nil, "Another song's playlist state is never shown")
    // The follow-up read is the playlist read for whatever plays by then.
    #expect(bridge.requests[2].command == "snapshot")
    let playlistsOfThird = BridgeResponse(ok: true, running: true, playerState: "playing", track: third,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: true),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil)
    bridge.finish(playlistsOfThird)
    try await waitFor { !model.refreshing }
    #expect(model.snapshot?.track == third)
    #expect(model.snapshot?.favorites?.contains == true)
    #expect(model.snapshot?.month?.contains == false)
    // A click now saves the third song.
    model.save(to: ["month"])
    try await waitFor { bridge.requests.last?.command == "add" }
    #expect(bridge.requests.last?.track == third)
    bridge.finish(response(track: third, results: [result("month")]), command: "add")
    try await waitFor { !model.busy }
    #expect(model.snapshot?.month?.contains == true)
    try await waitFor { bridge.pendingCommands == ["snapshot"] }
    bridge.finish(playlistsOfThird.applying([result("month")], monthName: "October 2026"))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func clickInASongsLastSecondsSavesThatSongAndSaysSo() async throws {
    let (model, bridge, _) = try await readyModel()
    var receipt: SaveReceipt?
    model.onCompletion = { receipt = $0 }
    model.save(to: ["favorites", "month"])
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].track == song)
    // The song ends while the save runs.
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(track: nextSong, full: false), command: "nowPlaying")
    try await waitFor { model.snapshot?.track == nextSong }
    #expect(model.busy)
    bridge.finish(response(results: [result("favorites"), result("month")]), command: "add")
    try await waitFor { !model.busy }
    #expect(receipt?.track == song)
    #expect(receipt?.title == "Saved to both playlists")
    #expect(model.message == "“Selected song”\nAdded to Favorites.\nAdded to October 2026.")
    #expect(model.snapshot?.track == nextSong)
    #expect(model.snapshot?.favorites?.contains != true, "The next song is not marked as saved")
    try await waitFor { bridge.requests.count == 4 }
    bridge.finish(response(track: nextSong, full: false))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func aSongThatCanNoLongerBeConfirmedIsNotShownAsPlaying() async throws {
    let (model, bridge, _) = try await readyModel()
    model.staleAfter = 0
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    bridge.fail()
    try await waitFor { !model.refreshing }
    #expect(model.snapshot == nil)
    #expect(model.canSave == false)
    #expect(model.isError)
}

@Test func songIdentityIgnoresThePlaylistItPlaysFrom() {
    var fromPlaylist = song
    fromPlaylist.playlistID = "PLAYLIST-1"
    #expect(fromPlaylist == song)
    #expect(song != nextSong)
}

@Test @MainActor func saveCarriesThePlaylistTheSongPlayedFrom() async throws {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    let bridge = ControlledBridge()
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false }, currentMonth: { "October 2026" })
    var playing = song
    playing.playlistID = "PLAYLIST-1"
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    bridge.finish(response(track: playing))
    try await waitFor { !model.refreshing }
    model.save(to: ["month"])
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].track?.playlistID == "PLAYLIST-1")
    bridge.finish(response(results: [result("month")]))
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

// "LEVII'S JEANS" by "Beyoncé & Post Malone", 16 November 2026: the accent
// did not survive the hand-off to the helper, and the save was refused.
private let accented = MusicTrack(id: "C2EE6ABAF44E762E", name: "LEVII'S JEANS", artist: "Beyonc\u{E9} & Post Malone",
                                  album: "COWBOY CARTER \u{1F920} Z\u{FC}rich", duration: 257.6990051269531, playlistID: "08D7C16738BCE811")

@Test func helperArgumentIsPlainASCIIAndKeepsEveryCharacter() throws {
    let request = BridgeRequest(command: "add", monthName: "November 2026", favoritesID: "A", track: accented, targets: ["month"])
    let argument = try request.argument()
    #expect(argument.unicodeScalars.allSatisfy { $0.isASCII })
    #expect(argument.contains("Beyonc\\u00e9"))
    let decoded = try JSONDecoder().decode([String: AnyDecodable].self, from: Data(argument.utf8))
    let track = try #require(decoded["track"]?.value as? [String: Any])
    #expect(Array((track["artist"] as? String ?? "").unicodeScalars) == Array(accented.artist.unicodeScalars))
    #expect(Array((track["album"] as? String ?? "").unicodeScalars) == Array(accented.album.unicodeScalars))
    #expect(track["duration"] as? Double == accented.duration)
}

/// Runs the real hand-off: this process, `osascript`, a helper script. The
/// script answers with the song it received.
@Test @MainActor func accentedSongReachesTheHelperExactlyAsSent() async throws {
    let script = FileManager.default.temporaryDirectory.appendingPathComponent("tunebar-echo-\(UUID()).js")
    try """
    function run(argv) {
      var request = JSON.parse(argv[0]);
      return JSON.stringify({ ok: true, running: true, playerState: "playing", track: request.track });
    }
    """.write(to: script, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: script) }
    let bridge = MusicBridge(script: script)
    let answer = try await bridge.execute(BridgeRequest(command: "add", monthName: "November 2026",
        favoritesID: "A", track: accented, targets: ["month"]))
    let received = try #require(answer.track)
    // Scalar by scalar: Swift's == would also accept the rewritten accent.
    #expect(Array(received.artist.unicodeScalars) == Array(accented.artist.unicodeScalars))
    #expect(Array(received.album.unicodeScalars) == Array(accented.album.unicodeScalars))
    #expect(Array(received.name.unicodeScalars) == Array(accented.name.unicodeScalars))
    #expect(received.duration == accented.duration)
    #expect(received.playlistID == accented.playlistID)
}

private struct AnyDecodable: Decodable {
    let value: Any
    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let dictionary = try? container.decode([String: AnyDecodable].self) { value = dictionary.mapValues(\.value) }
        else if let array = try? container.decode([AnyDecodable].self) { value = array.map(\.value) }
        else if let string = try? container.decode(String.self) { value = string }
        else if let number = try? container.decode(Double.self) { value = number }
        else if let flag = try? container.decode(Bool.self) { value = flag }
        else { value = NSNull() }
    }
}

private func failure(_ message: String, code: Int? = nil) -> BridgeResponse {
    BridgeResponse(ok: false, running: nil, playerState: nil, track: nil, favorites: nil, month: nil,
                   created: nil, results: nil, error: message, code: code)
}

@Test @MainActor func unconfirmedSaveRereadsPlaylistsAndShowsWhatMusicHas() async throws {
    let (model, bridge, _) = try await readyModel()
    var receipt: SaveReceipt?
    model.onCompletion = { receipt = $0 }
    model.save(to: ["favorites", "month"])
    try await waitFor { bridge.requests.count == 2 }
    // The helper was stopped after its time limit: the outcome is unknown.
    bridge.fail()
    try await waitFor { bridge.requests.count == 3 }
    #expect(receipt?.title == "Couldn’t confirm the save")
    #expect(bridge.requests.last?.command == "snapshot")
    // Music had finished one of the two writes.
    let truth = BridgeResponse(ok: true, running: true, playerState: "playing", track: song,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: true),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil)
    bridge.finish(truth)
    try await waitFor { !model.refreshing }
    #expect(model.snapshot?.favorites?.contains == true)
    #expect(model.snapshot?.month?.contains == false)
    #expect(model.isError)
    #expect(model.canSave)
}

@Test @MainActor func refusedSaveKeepsTheReasonAndCanBeRetried() async throws {
    let (model, bridge, _) = try await readyModel()
    model.save(to: ["month"])
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(failure("The current song changed. Nothing was added."))
    try await waitFor { bridge.requests.count == 3 }
    #expect(model.message?.contains("The current song changed. Nothing was added.") == true)
    #expect(model.isError)
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    #expect(model.save(to: ["month"]))
    try await waitFor { bridge.requests.count == 4 }
    #expect(bridge.requests.last?.command == "add")
    bridge.finish(response(results: [result("month")]))
    try await waitFor { bridge.requests.count == 5 }
    #expect(model.isError == false)
    #expect(model.snapshot?.month?.contains == true)
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func playlistIDFromAnotherMacIsReplacedByTheOneMusicHas() async throws {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    defaults.set("id-from-the-old-mac", forKey: "favoritesID")
    let bridge = ControlledBridge()
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false }, currentMonth: { "October 2026" })
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    #expect(bridge.requests.last?.favoritesID == "id-from-the-old-mac")
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    #expect(defaults.string(forKey: "favoritesID") == "a")
    model.save(to: ["favorites"])
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests.last?.favoritesID == "a")
    bridge.finish(response(results: [result("favorites")]))
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

@Test @MainActor func missingPlaylistNeverOverwritesTheStoredID() async throws {
    let (model, bridge, defaults) = try await readyModel()
    #expect(defaults.string(forKey: "favoritesID") == "a")
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    let missing = BridgeResponse(ok: true, running: true, playerState: "playing", track: song,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: false, contains: false),
        month: MusicPlaylist(id: nil, name: "October 2026", exists: false, contains: false),
        created: nil, results: nil, error: nil, code: nil)
    bridge.finish(missing)
    try await waitFor { !model.refreshing }
    #expect(defaults.string(forKey: "favoritesID") == "a")
    #expect(model.snapshot?.favorites?.exists == false)
    #expect(model.snapshot?.month?.exists == false)
}

@Test @MainActor func missingMusicPermissionIsShownUntilItWorksAgain() async throws {
    let (model, bridge, _) = try await readyModel()
    #expect(model.permissionDenied == false)
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(failure("TuneBar is not allowed to control Music.", code: TuneBarError.notAuthorized))
    try await waitFor { !model.refreshing }
    // Unlike a transient read failure, this one is shown over a cached song.
    #expect(model.permissionDenied)
    #expect(model.isError)
    #expect(model.message == "TuneBar is not allowed to control Music.")
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
    #expect(model.permissionDenied == false)
}

@Test @MainActor func closedMusicDisablesSavingWithoutAskingMusic() async throws {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    let bridge = ControlledBridge()
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { false }, podcastsIsRunning: { false }, currentMonth: { "October 2026" })
    model.refresh(connect: true)
    try await waitFor { model.message != nil }
    #expect(bridge.requests.isEmpty)
    #expect(model.canSave == false)
    #expect(model.save(to: ["favorites", "month"]) == false)
    #expect(model.message == "Open Apple Music and play a song.")
}

@Test @MainActor func saveInANewMonthIsHeldBackUntilTheMenuShowsThatMonth() async throws {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    let bridge = ControlledBridge()
    var month = "October 2026"
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false }, currentMonth: { month })
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    month = "November 2026"
    #expect(model.save(to: ["month"]) == false)
    #expect(model.message?.contains("A new month has started") == true)
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests.last?.command == "snapshot")
    #expect(bridge.requests.last?.monthName == "November 2026")
    let november = BridgeResponse(ok: true, running: true, playerState: "playing", track: song,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: false),
        month: MusicPlaylist(id: nil, name: "November 2026", exists: false, contains: false),
        created: nil, results: nil, error: nil, code: nil)
    bridge.finish(november)
    try await waitFor { !model.refreshing }
    #expect(model.monthName == "November 2026")
    #expect(model.save(to: ["month"]))
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests.last?.monthName == "November 2026")
    bridge.finish(response(results: [SaveResult(target: "month", name: "November 2026", status: "added", message: nil)]))
    try await waitFor { bridge.requests.count == 4 }
    #expect(model.snapshot?.month?.contains == true)
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

// MARK: - Menu bar symbol (the checkmark used to stay until the menu was opened)

private let note = "music.note.list", check = "checkmark.circle", warning = "exclamationmark.circle"

/// Holds each completion reset until the test lets it run, so the tests decide
/// which reset fires when, without waiting 1.8 seconds.
@MainActor
private final class ResetGate {
    private var waiting: [CheckedContinuation<Void, Never>?] = []
    var started: Int { waiting.count }
    func pause() async { await withCheckedContinuation { waiting.append($0) } }
    /// Lets the `index`th reset (0 = the oldest) run, once it is waiting.
    func release(_ index: Int) async throws {
        try await waitFor { waiting.count > index }
        waiting[index]?.resume()
        waiting[index] = nil
    }
}

/// Records every symbol the menu bar shows, in order, without repeats.
@MainActor
private final class SymbolTimeline {
    private(set) var symbols: [String] = []
    private let model: TuneBarModel
    init(_ model: TuneBarModel) {
        self.model = model
        record()
    }
    private func record() {
        let symbol = withObservationTracking { model.menuSymbol } onChange: { [weak self] in
            Task { @MainActor in self?.record() }
        }
        if symbols.last != symbol { symbols.append(symbol) }
    }
}

@MainActor
private func gatedModel() async throws -> (TuneBarModel, ControlledBridge, ResetGate, SymbolTimeline) {
    let (model, bridge, _) = try await readyModel()
    let gate = ResetGate()
    model.completionPause = { await gate.pause() }
    return (model, bridge, gate, SymbolTimeline(model))
}

/// One save to Favorites, answered with `status`, then its follow-up read.
@MainActor
private func add(_ model: TuneBarModel, _ bridge: ControlledBridge, _ timeline: SymbolTimeline,
                 status: String = "added", symbol: String = check) async throws {
    #expect(model.save(to: ["favorites"]))
    try await waitFor { timeline.symbols.last == "clock" }
    try await waitFor { bridge.pendingCommands.contains("add") }
    bridge.finish(response(results: [result("favorites", status)]), command: "add")
    try await waitFor { timeline.symbols.last == symbol }
    let read = status == "failed" ? "snapshot" : "nowPlaying"
    try await waitFor { bridge.pendingCommands == [read] }
    bridge.finish(response(full: read == "snapshot"))
    try await waitFor { !model.refreshing }
}

@MainActor
private func settle() async { for _ in 0..<50 { await Task.yield() } }

@Test @MainActor func checkmarkAfterOneAddGoesBackToTheNote() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    try await add(model, bridge, timeline)
    try await waitFor { gate.started == 1 }
    #expect(model.menuSymbol == check)
    try await gate.release(0)
    try await waitFor { model.menuSymbol == note }
    try await waitFor { timeline.symbols.count == 4 }
    #expect(timeline.symbols == [note, "clock", check, note])
}

@Test @MainActor func threeQuickAddsKeepTheLastCheckmarkForItsFullTime() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    try await add(model, bridge, timeline)
    try await add(model, bridge, timeline)
    try await add(model, bridge, timeline)
    try await waitFor { gate.started == 3 }
    // The first two resets come due while the third checkmark shows: they
    // belong to older saves and must not clear it early.
    try await gate.release(0)
    try await gate.release(1)
    await settle()
    #expect(model.menuSymbol == check)
    try await gate.release(2)
    try await waitFor { model.menuSymbol == note }
    try await waitFor { timeline.symbols.count == 8 }
    #expect(timeline.symbols == [note, "clock", check, "clock", check, "clock", check, note])
}

@Test @MainActor func warningAfterAFailedSaveGoesBackToTheNoteButTheMenuKeepsTheError() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    try await add(model, bridge, timeline, status: "failed", symbol: warning)
    try await gate.release(0)
    try await waitFor { timeline.symbols.count == 4 }
    #expect(timeline.symbols == [note, "clock", warning, note])
    #expect(model.isError)
    #expect(model.message?.contains("Music rejected the write.") == true)
}

@Test @MainActor func warningForASaveThatCouldNotStartGoesBackToTheNote() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    model.freshFor = 0
    let viewID = UUID()
    model.menuOpened(viewID)
    try await waitFor { bridge.requests.count == 2 }
    #expect(model.save(to: ["month"]))
    model.menuClosed(viewID)
    bridge.finish(BridgeResponse(ok: true, running: true, playerState: "stopped", track: nil,
        favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: false),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil))
    try await waitFor { model.menuSymbol == warning }
    try await waitFor { !model.refreshing }
    try await gate.release(0)
    try await waitFor { timeline.symbols.count == 4 }
    #expect(timeline.symbols == [note, "clock", warning, note])
    #expect(model.message == "No song is playing in Music, so nothing was saved.")
}

@Test @MainActor func wakingFromSleepShowsTheNoteAgain() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    try await add(model, bridge, timeline)
    #expect(model.menuSymbol == check)
    model.didWake()
    #expect(model.menuSymbol == note, "Waking clears a leftover checkmark at once")
    try await waitFor { bridge.pendingCommands == ["snapshot"] }
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    try await gate.release(0) // the reset that was due during sleep has nothing left to do
    await settle()
    #expect(model.menuSymbol == note)
    #expect(timeline.symbols == [note, "clock", check, note])
}

@Test @MainActor func openingTheMenuClearsTheCheckmarkAtOnce() async throws {
    let (model, bridge, gate, timeline) = try await gatedModel()
    try await add(model, bridge, timeline)
    let viewID = UUID()
    model.menuOpened(viewID)
    #expect(model.menuSymbol == note)
    model.menuClosed(viewID)
    try await gate.release(0)
    await settle()
    #expect(model.menuSymbol == note)
}

@Test @MainActor func checkmarkResetsOnItsOwnWithARealClock() async throws {
    let (model, bridge, _) = try await readyModel()
    model.completionPause = { try await ContinuousClock().sleep(for: .milliseconds(50)) }
    let timeline = SymbolTimeline(model)
    try await add(model, bridge, timeline)
    let deadline = ContinuousClock.now + .seconds(5)
    while model.menuSymbol != note, ContinuousClock.now < deadline {
        try await ContinuousClock().sleep(for: .milliseconds(10))
    }
    try await waitFor { timeline.symbols.count == 4 }
    #expect(timeline.symbols == [note, "clock", check, note])
}

@Test @MainActor func defaultConfirmationLastsAboutTwoSeconds() async throws {
    let (model, bridge, _) = try await readyModel()
    let clock = ContinuousClock()
    let start = clock.now
    var timeline: [(Duration, String)] = [(.zero, model.menuSymbol)]
    let poll = Task { @MainActor in
        while !Task.isCancelled {
            if timeline.last?.1 != model.menuSymbol { timeline.append((clock.now - start, model.menuSymbol)) }
            try? await clock.sleep(for: .milliseconds(10))
        }
    }
    defer { poll.cancel() }
    try await add(model, bridge, SymbolTimeline(model))
    let shown = clock.now
    while model.menuSymbol == check, clock.now - shown < .seconds(5) {
        try await clock.sleep(for: .milliseconds(10))
    }
    let lasted = clock.now - shown
    try await clock.sleep(for: .milliseconds(30))
    print("Menu bar symbol timeline: " + timeline.map { "\($0.0.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2)))) \($0.1)" }.joined(separator: " → "))
    #expect(model.menuSymbol == note)
    #expect(lasted >= .milliseconds(1700) && lasted < .seconds(5), "The checkmark shows for about 1.8 s, not \(lasted)")
}

// Songs in a podcast episode that has a song list, played in Podcasts.

private let chartSong = MusicTrack(id: "podcast:radio-show-2026-12-03-23-58-16:210", name: "D\u{E9}j\u{E0} vu",
    artist: "Beyonc\u{E9}", album: "", duration: 0, source: "podcasts",
    link: "https://music.apple.com/ch/album/deja-vu/3?i=4&uo=4")

private func chartResponse(running: Bool = true, reachable: Bool? = nil, track: MusicTrack? = chartSong) -> BridgeResponse {
    let playlists = running && reachable != nil
    return BridgeResponse(ok: true, running: running, playerState: "playing", track: track,
        favorites: playlists ? MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: false) : nil,
        month: playlists ? MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false) : nil,
        created: nil, results: nil, error: nil, code: nil, reachable: reachable)
}

/// Which of the two apps runs, changeable during a test.
@MainActor private final class RunningApps { var music = true; var podcasts = true }

@MainActor
private func podcastModel(music: Bool = true, podcasts: Bool = true) throws -> (TuneBarModel, ControlledBridge, RunningApps) {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    defaults.set("~/Music/episode-songs", forKey: "episodeSongsFolder")
    let bridge = ControlledBridge(), apps = RunningApps()
    apps.music = music
    apps.podcasts = podcasts
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false, musicIsRunning: { apps.music },
                            podcastsIsRunning: { apps.podcasts }, currentMonth: { "October 2026" })
    return (model, bridge, apps)
}

@Test @MainActor func theHelperLooksAtPodcastsOnlyWhilePodcastsRuns() async throws {
    let (model, bridge, apps) = try podcastModel(podcasts: false)
    model.refresh()
    try await waitFor { bridge.requests.count == 1 }
    #expect(bridge.requests[0].episodes == nil)
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    apps.podcasts = true
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].episodes == NSHomeDirectory() + "/Music/episode-songs")
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
    // Without a folder in the settings, Podcasts is never looked at.
    let (plain, plainBridge, _) = try await readyModel()
    plain.refresh()
    try await waitFor { plainBridge.requests.count == 2 }
    #expect(plainBridge.requests.allSatisfy { $0.episodes == nil })
    plainBridge.finish(response())
    try await waitFor { !plain.refreshing }
}

@Test @MainActor func withMusicClosedOnlyAnOpenMenuAsksAboutPodcasts() async throws {
    let (model, bridge, _) = try podcastModel(music: false)
    model.refreshPlayback()
    try await waitFor { !model.refreshing }
    await settle()
    #expect(bridge.requests.isEmpty, "No extra work in the background")
    let menu = UUID()
    model.menuOpened(menu)
    try await waitFor { bridge.requests.count == 1 }
    bridge.finish(chartResponse(running: false))
    try await waitFor { model.snapshot?.track == chartSong }
    #expect(!model.canSave, "Nothing can be saved while Music is closed")
    model.refresh(connect: true)
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(chartResponse(running: false, track: nil))
    try await waitFor { model.snapshot == nil }
    #expect(model.message == "Open Apple Music and play a song.", "Any other podcast: as before")
}

@Test @MainActor func theEpisodesSongOnScreenIsSavedAlsoWhenTheEpisodeMovesOn() async throws {
    let (model, bridge, _) = try podcastModel()
    model.refresh()
    try await waitFor { bridge.requests.count == 1 }
    bridge.finish(chartResponse(reachable: true))
    try await waitFor { model.canSave }
    #expect(model.save(to: ["favorites", "month"]))
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].track == chartSong)
    #expect(bridge.requests[1].track?.source == "podcasts")
    #expect(bridge.requests[1].episodes == nil, "A save never looks at Podcasts")
    let next = MusicTrack(id: "podcast:x:400", name: "Next", artist: "B", album: "", duration: 0, source: "podcasts")
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 3 }
    bridge.finish(chartResponse(track: next), command: "nowPlaying")
    try await waitFor { model.snapshot?.track == next }
    bridge.finish(response(results: [result("favorites"), result("month")]), command: "add")
    try await waitFor { !model.busy }
    #expect(model.message?.contains(chartSong.name) == true)
    #expect(model.snapshot?.favorites?.contains != true, "The next song is not marked as saved")
}

@Test @MainActor func aSongThatIsNowhereCannotBeSavedAndIsCheckedAgainWhenTheMenuOpens() async throws {
    let (model, bridge, _) = try podcastModel()
    model.refresh()
    try await waitFor { bridge.requests.count == 1 }
    bridge.finish(chartResponse(reachable: false))
    try await waitFor { model.snapshot?.reachable == false }
    #expect(!model.canSave)
    #expect(!model.save(to: ["month"]))
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 2 }
    bridge.finish(chartResponse())
    try await waitFor { !model.refreshing }
    #expect(model.snapshot?.reachable == false, "A quick read of the same song keeps what is known")
    // He added it in Music and opens TuneBar again, well within the minute.
    model.menuOpened(UUID())
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests[2].command == "snapshot")
    bridge.finish(chartResponse(reachable: true))
    try await waitFor { model.canSave }
}

@Test @MainActor func aHelperThatDiesOnPodcastsIsAskedAgainWithoutIt() async throws {
    let (model, bridge, _) = try podcastModel()
    model.refresh()
    try await waitFor { bridge.requests.count == 1 }
    #expect(bridge.requests[0].episodes != nil)
    bridge.fail()
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests[1].episodes == nil)
    bridge.finish(response())
    try await waitFor { !model.refreshing }
    #expect(model.snapshot?.track == song)
    #expect(model.message == nil)
    model.refreshPlayback()
    try await waitFor { bridge.requests.count == 3 }
    #expect(bridge.requests[2].episodes == nil, "Podcasts stays out for a while")
    bridge.finish(response(full: false))
    try await waitFor { !model.refreshing }
}

@Test func songLinksOpenInMusicAndNowhereElse() {
    func track(_ link: String?) -> MusicTrack {
        MusicTrack(id: "p", name: "A", artist: "B", album: "", duration: 0, source: "podcasts", link: link)
    }
    #expect(track(chartSong.link).musicURL?.absoluteString == "music://music.apple.com/ch/album/deja-vu/3?i=4&uo=4")
    #expect(!track(chartSong.link).linkIsSearch)
    #expect(track("https://music.apple.com/ch/search?term=A+B").linkIsSearch)
    for link in [nil, "", "http://music.apple.com/x", "https://example.test/x", "file:///etc/hosts", "https://music.apple.com.example.test/"] {
        #expect(track(link).musicURL == nil)
    }
}

/// The real hand-off with the real helper code and a real list file: an
/// accented song from the file to the app and back to the helper. Only Music
/// and the private Now Playing interface are replaced.
@Test @MainActor func accentedEpisodeSongSurvivesTheFileAndBothHandOffs() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("tunebar-Z\u{FC}rich-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let list: [String: Any] = ["version": 1, "songs": [["start": 210, "title": chartSong.name, "artist": chartSong.artist,
                                                        "link": chartSong.link ?? ""]]]
    try JSONSerialization.data(withJSONObject: list)
        .write(to: folder.appendingPathComponent("radio-show-2026-12-03-23-58-16.json"))
    let helper = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Resources/MusicBridge.js"), encoding: .utf8)
    let script = folder.appendingPathComponent("helper.js")
    try (helper + """

    function run(argv) {
      var request = JSON.parse(argv[0]);
      if (request.track) return JSON.stringify({ ok: true, track: validateExpectedTrack(request.track) });
      var podcasts = makePodcastReader();
      podcasts.playback = function () {
        return { app: "com.apple.podcasts", playing: false, episode: "radio-show-2026-12-03-23-58-16", elapsed: 300, duration: 3882 };
      };
      var adapter = makeJXAAdapter(null, podcasts);
      adapter.isRunning = function () { return false; };
      return JSON.stringify(executeRequest(request, adapter));
    }
    """).write(to: script, atomically: true, encoding: .utf8)
    let bridge = MusicBridge(script: script)
    let shown = try await bridge.execute(BridgeRequest(command: "nowPlaying", monthName: "December 2026",
        episodes: folder.path(percentEncoded: false)))
    let onScreen = try #require(shown.track, "\(shown.podcastNote ?? shown.error ?? "no answer")")
    let saved = try await bridge.execute(BridgeRequest(command: "add", monthName: "December 2026", track: onScreen, targets: ["month"]))
    for track in [onScreen, try #require(saved.track)] {
        #expect(Array(track.name.unicodeScalars) == Array(chartSong.name.unicodeScalars))
        #expect(Array(track.artist.unicodeScalars) == Array(chartSong.artist.unicodeScalars))
        #expect(track.id == chartSong.id)
        #expect(track.link == chartSong.link)
        #expect(track.isFromPodcasts)
    }
}

// MARK: - Christmas playlist (10 November to 31 December)

@Test(arguments: [
    ("2026-11-09T22:59:59Z", "Europe/Zurich", nil),
    ("2026-11-09T23:00:00Z", "Europe/Zurich", "Christmas 2026"),
    ("2026-12-11T12:00:00Z", "Europe/Zurich", "Christmas 2026"),
    ("2026-12-31T22:59:59Z", "Europe/Zurich", "Christmas 2026"),
    ("2026-12-31T23:00:00Z", "Europe/Zurich", nil),
    ("2027-01-01T00:30:00Z", "America/Los_Angeles", "Christmas 2026"),
    ("2027-06-15T12:00:00Z", "Europe/Zurich", nil),
    ("2027-11-10T12:00:00Z", "Europe/Zurich", "Christmas 2027")
] as [(String, String, String?)])
func christmasSeasonFollowsLocalCalendar(value: (String, String, String?)) throws {
    let date = try #require(ISO8601DateFormatter().date(from: value.0))
    let timeZone = try #require(TimeZone(identifier: value.1))
    #expect(ChristmasName.current(at: date, timeZone: timeZone) == value.2)
}

private func christmasResponse(exists: Bool, contains: Bool = false, results: [SaveResult]? = nil) -> BridgeResponse {
    var answer = response(results: results)
    answer.christmas = MusicPlaylist(id: exists ? "x" : nil, name: "Christmas 2026", exists: exists, contains: contains)
    return answer
}

@Test @MainActor func christmasPlaylistIsCreatedReadAndSavedToInSeasonAndGoneAfterIt() async throws {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(true, forKey: "christmasPlaylist")
    let bridge = ControlledBridge()
    var season: String? = "Christmas 2026"
    let model = TuneBarModel(bridge: bridge, defaults: defaults, monitor: false,
                            musicIsRunning: { true }, podcastsIsRunning: { false },
                            currentMonth: { "October 2026" }, currentChristmas: { season })
    #expect(model.christmasName == "Christmas 2026")
    model.refresh()
    try await waitFor { bridge.continuation != nil }
    #expect(bridge.requests.last?.christmasName == "Christmas 2026")
    bridge.finish(christmasResponse(exists: false))
    // The first read leads to both playlists being ensured, one after the other.
    try await waitFor { bridge.pendingCommands.contains("ensureMonth") }
    bridge.finish(BridgeResponse(ok: true, running: nil, playerState: nil, track: nil, favorites: nil,
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: nil),
        created: false, results: nil, error: nil, code: nil), command: "ensureMonth")
    try await waitFor { bridge.pendingCommands.contains("ensureChristmas") }
    #expect(bridge.requests.last { $0.command == "ensureChristmas" }?.christmasName == "Christmas 2026")
    var made = BridgeResponse(ok: true, running: nil, playerState: nil, track: nil, favorites: nil, month: nil,
        created: true, results: nil, error: nil, code: nil)
    made.christmas = MusicPlaylist(id: "x", name: "Christmas 2026", exists: true, contains: nil)
    bridge.finish(made, command: "ensureChristmas")
    try await waitFor { model.message == "Created Christmas 2026." }
    while bridge.continuation != nil || model.refreshing {
        bridge.finish(christmasResponse(exists: true))
        await Task.yield()
    }
    #expect(model.snapshot?.christmas?.exists == true)
    #expect(bridge.requests.filter { $0.command == "ensureChristmas" }.count == 1)

    #expect(model.save(to: ["christmas"]))
    try await waitFor { bridge.pendingCommands.contains("add") }
    let add = try #require(bridge.requests.last)
    #expect(add.targets == ["christmas"])
    #expect(add.christmasName == "Christmas 2026")
    bridge.finish(response(results: [SaveResult(target: "christmas", name: "Christmas 2026", status: "added", message: nil)]),
                  command: "add")
    try await waitFor { !model.busy }
    #expect(model.snapshot?.christmas?.contains == true)
    #expect(model.snapshot?.month?.contains == false)
    #expect(model.message?.contains("Added to Christmas 2026.") == true)

    // 1 January: the row is gone and a click that still names it saves nothing.
    season = nil
    let before = bridge.requests.filter { $0.command == "add" }.count
    #expect(model.save(to: ["christmas"]) == false)
    #expect(model.christmasName == nil)
    #expect(model.snapshot?.christmas == nil)
    #expect(bridge.requests.filter { $0.command == "add" }.count == before)
}

@Test @MainActor func aFavoritesPlaylistWithAnotherNameIsLookedUpAfresh() async throws {
    let (model, bridge, defaults) = try await readyModel()
    #expect(model.favoritesName == "Favorites")
    #expect(bridge.requests.last?.favoritesName == "Favorites")
    defaults.set("old-id", forKey: "favoritesID")
    model.setFavoritesName("  Keepers ")
    try await waitFor { bridge.requests.count == 2 }
    #expect(bridge.requests.last?.command == "snapshot")
    #expect(bridge.requests.last?.favoritesName == "Keepers")
    #expect(bridge.requests.last?.favoritesID == nil)
    #expect(defaults.string(forKey: "favoritesName") == "Keepers")
    bridge.finish(BridgeResponse(ok: true, running: true, playerState: "playing", track: song,
        favorites: MusicPlaylist(id: "k", name: "Keepers", exists: true, contains: false),
        month: MusicPlaylist(id: "m", name: "October 2026", exists: true, contains: false),
        created: nil, results: nil, error: nil, code: nil))
    try await waitFor { !model.refreshing }
    #expect(defaults.string(forKey: "favoritesID") == "k")
    #expect(model.save(to: ["favorites"]))
    try await waitFor { bridge.pendingCommands.contains("add") }
    #expect(bridge.requests.last?.favoritesName == "Keepers")
    bridge.finish(response(results: [SaveResult(target: "favorites", name: "Keepers", status: "added", message: nil)]), command: "add")
    try await waitFor { !model.busy }
    // A model started later reads the name from the settings.
    let later = TuneBarModel(bridge: ControlledBridge(), defaults: defaults, monitor: false,
                             musicIsRunning: { true }, podcastsIsRunning: { false }, currentMonth: { "October 2026" })
    #expect(later.favoritesName == "Keepers")
}

@Test @MainActor func theChristmasPlaylistIsOffUntilItIsSwitchedOn() async throws {
    let (model, bridge, _) = try await readyModel()
    #expect(model.christmasName == nil)
    #expect(model.save(to: ["christmas"]) == false)
    #expect(bridge.requests.allSatisfy { $0.christmasName == nil && $0.command != "ensureChristmas" && $0.command != "add" })
}
