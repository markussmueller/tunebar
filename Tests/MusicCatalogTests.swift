import Foundation
import Testing
@testable import TuneBarCore

// Songs that are not in the library, added through Apple Music. Everything here
// is a fake: no test can reach Apple Music or show a permission prompt.

private let direct = MusicTrack(id: "podcast:x:210", name: "New Song", artist: "New Artist", album: "", duration: 0,
    source: "podcasts", link: "https://music.apple.com/ch/album/new-song/3?i=42&uo=4")
private let searched = MusicTrack(id: "podcast:x:400", name: "New Song", artist: "New Artist", album: "", duration: 0,
    source: "podcasts", link: "https://music.apple.com/ch/search?term=New%20Song")
private let found = CatalogSong(id: "42", name: "New Song", artist: "New Artist", album: "New Song - Single", duration: 181.2, isrc: "A")

@MainActor
private final class FakeCatalog: MusicCatalog {
    var access = CatalogAccess.notAsked
    var allows = true
    var songs = [found]
    var addError: (any Error)?
    var lookupError: (any Error)?
    var tokenError: (any Error)?
    var calls: [String] = []

    func requestAccess() async -> Bool {
        calls.append("access")
        access = allows ? .allowed : .denied
        return allows
    }
    func renewToken() async throws { calls.append("token"); if let tokenError { throw tokenError } }
    func song(id: String) async throws -> CatalogSong? { calls.append("song \(id)"); if let lookupError { throw lookupError }; return songs.first }
    func search(_ term: String) async throws -> [CatalogSong] { calls.append("search \(term)"); if let lookupError { throw lookupError }; return songs }
    func addToLibrary(id: String) async throws {
        calls.append("add \(id)")
        if let addError { throw addError }
    }
}

/// Answers reads with the song on screen and saves from a list of answers.
@MainActor
private final class ScriptedBridge: MusicBridging {
    let track: MusicTrack
    var answers: [BridgeResponse]
    var saves: [BridgeRequest] = []
    var several = false
    var inFavorites = false, inMonth = false
    init(_ track: MusicTrack, _ answers: [BridgeResponse]) { self.track = track; self.answers = answers }

    func execute(_ request: BridgeRequest) async throws -> BridgeResponse {
        guard request.command == "add" else {
            return BridgeResponse(ok: true, running: true, playerState: "playing", track: track,
                favorites: MusicPlaylist(id: "a", name: "Favorites", exists: true, contains: inFavorites),
                month: MusicPlaylist(id: "m", name: "December 2026", exists: true, contains: inMonth),
                created: nil, results: nil, error: nil, code: nil, reachable: several, severalVersions: several ? true : nil)
        }
        saves.append(request)
        guard !answers.isEmpty else { throw TuneBarError(message: "Unexpected save") }
        return answers.removeFirst()
    }
}

private func answer(_ status: String, code: Int? = nil, inLibrary: Bool? = nil) -> BridgeResponse {
    BridgeResponse(ok: true, running: nil, playerState: nil, track: nil, favorites: nil, month: nil, created: nil,
        results: [SaveResult(target: "favorites", name: "Favorites", status: status, message: "Reason.", code: code),
                  SaveResult(target: "month", name: "December 2026", status: status, message: "Reason.", code: code)],
        error: nil, code: nil, inLibrary: inLibrary)
}
private let missing = answer("failed", code: 9002)
private let added = answer("added", inLibrary: true)

@MainActor
private func waitUntil(_ predicate: () -> Bool) async throws {
    for _ in 0..<10_000 {
        if predicate() { return }
        await Task.yield()
    }
    throw TuneBarError(message: "Test operation did not reach its expected state.")
}

@MainActor
private func model(_ track: MusicTrack, _ answers: [BridgeResponse], catalog: FakeCatalog) async throws -> (TuneBarModel, ScriptedBridge) {
    let defaults = try #require(UserDefaults(suiteName: "TuneBarTests.\(UUID())"))
    defaults.set(true, forKey: "connected")
    defaults.set(false, forKey: "autoCreate")
    let bridge = ScriptedBridge(track, answers)
    bridge.several = answers.first?.versions != nil
    let model = TuneBarModel(bridge: bridge, catalog: catalog, defaults: defaults, monitor: false,
                             musicIsRunning: { true }, podcastsIsRunning: { true }, currentMonth: { "December 2026" })
    model.refresh()
    try await waitUntil { model.snapshot != nil && !model.refreshing }
    return (model, bridge)
}

@Test @MainActor func oneClickAddsANewSongToTheLibraryAndBothPlaylists() async throws {
    let catalog = FakeCatalog()
    let (model, bridge) = try await model(direct, [missing, added], catalog: catalog)
    var receipt: SaveReceipt?
    model.onCompletion = { receipt = $0 }
    #expect(model.canSave && model.addsNewSong && model.asksForAppleMusic)
    let menu = UUID()
    model.menuOpened(menu)
    model.refreshPlayback()
    model.menuClosed(menu)
    try await waitUntil { !model.refreshing }
    #expect(catalog.calls.isEmpty, "Looking at the song never asks Apple Music or macOS for anything")

    #expect(model.save(to: ["favorites", "month"]))
    try await waitUntil { !model.busy }
    #expect(catalog.calls == ["access", "song 42", "add 42"])
    #expect(bridge.saves.count == 2)
    #expect(bridge.saves[0].track == direct)
    #expect(bridge.saves[1].track == MusicTrack(id: "catalog:42", name: "New Song", artist: "New Artist",
        album: "New Song - Single", duration: 181.2))
    #expect(bridge.saves[1].track?.source == "catalog")
    #expect(bridge.saves[1].targets == ["favorites", "month"])
    #expect(receipt?.title == "Saved to both playlists" && receipt?.track == direct)
    #expect(model.message == "“New Song”\nAdded to your library.\nAdded to Favorites.\nAdded to December 2026.")
}

@Test @MainActor func aSongMusicCanSaveNeverInvolvesAppleMusic() async throws {
    let catalog = FakeCatalog()
    let (model, _) = try await model(direct, [answer("alreadyPresent", inLibrary: true)], catalog: catalog)
    #expect(model.save(to: ["favorites", "month"]))
    try await waitUntil { !model.busy }
    #expect(catalog.calls.isEmpty)
    #expect(model.message?.contains("library") == false)
}

@Test(arguments: [-1712, nil] as [Int?]) @MainActor
func otherFailuresAreNotAnsweredByAddingTheSong(code: Int?) async throws {
    let catalog = FakeCatalog()
    let (model, bridge) = try await model(direct, [answer("failed", code: code)], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(catalog.calls.isEmpty && bridge.saves.count == 1 && model.isError)
}

@Test @MainActor func withoutPermissionNothingIsAddedAndTheMenuSaysSo() async throws {
    let catalog = FakeCatalog()
    catalog.allows = false
    let (model, bridge) = try await model(direct, [missing], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(catalog.calls == ["access"] && bridge.saves.count == 1)
    #expect(model.isError && model.message?.contains("Nothing was added") == true)
    #expect(model.appleMusicDenied && !model.addsNewSong && !model.canSave)
}

@Test @MainActor func anUnconfirmedAddIsNeverCalledSaved() async throws {
    let refused = FakeCatalog()
    refused.addError = TuneBarError(message: "Apple Music answered 403.")
    let (first, bridge) = try await model(direct, [missing], catalog: refused)
    first.save(to: ["favorites", "month"])
    try await waitUntil { !first.busy }
    #expect(first.isError && first.message?.contains("Apple Music answered 403.") == true)
    #expect(bridge.saves.count == 1, "The playlists are not touched")

    // Apple Music accepted it, but the library copy never showed up.
    let (second, _) = try await model(direct, [missing, answer("failed")], catalog: FakeCatalog())
    second.save(to: ["favorites", "month"])
    try await waitUntil { !second.busy }
    #expect(second.isError && second.message?.contains("Added") == false)
}

@Test @MainActor func anUncertainSearchAsksBeforeAnythingIsAdded() async throws {
    let catalog = FakeCatalog()
    let other = CatalogSong(id: "43", name: "New Song", artist: "New Artist", album: "Deluxe", duration: 190, isrc: "B")
    catalog.songs = [found, other]
    let (model, bridge) = try await model(searched, [missing, missing, added], catalog: catalog)
    var receipt: SaveReceipt?
    model.onCompletion = { receipt = $0 }
    model.save(to: ["favorites", "month"])
    try await waitUntil { model.choice != nil }
    #expect(catalog.calls == ["access", "search New Song New Artist"])
    #expect(model.choice?.options == [.catalog(found), .catalog(other)] && !model.busy)
    #expect(receipt?.title == "Which song is it?", "The menu was closed, so the toast says it")

    model.choose(.catalog(other))
    #expect(model.choice == nil)
    try await waitUntil { !model.busy }
    #expect(catalog.calls.last == "add 43")
    #expect(catalog.calls.filter { $0.hasPrefix("search") }.count == 1)
    #expect(bridge.saves.last?.track?.album == "Deluxe")
    #expect(!model.isError)
}

@Test @MainActor func refusingEveryChoiceAddsNothing() async throws {
    let catalog = FakeCatalog()
    catalog.songs = [CatalogSong(id: "9", name: "New Song (Live)", artist: "New Artist", album: "", duration: 200)]
    let (model, bridge) = try await model(searched, [missing], catalog: catalog)
    model.save(to: ["month"])
    try await waitUntil { model.choice != nil }
    model.cancelChoice()
    model.choose(.catalog(catalog.songs[0]))
    await Task.yield()
    #expect(!model.busy && bridge.saves.count == 1 && !catalog.calls.contains { $0.hasPrefix("add") })
}

@Test @MainActor func aLinkToADifferentlyNamedSongIsShownFirst() async throws {
    let catalog = FakeCatalog()
    catalog.songs = [CatalogSong(id: "42", name: "Something Else", artist: "Somebody", album: "", duration: 200)]
    let (model, _) = try await model(direct, [missing], catalog: catalog)
    model.save(to: ["month"])
    try await waitUntil { model.choice != nil }
    #expect(!catalog.calls.contains { $0.hasPrefix("add") })
}

@Test @MainActor func aSongTheLibraryHasInAppleMusicsSpellingIsNotAddedTwice() async throws {
    let catalog = FakeCatalog()
    catalog.songs = [CatalogSong(id: "42", name: "NEW SONG", artist: "New Artist", album: "", duration: 181)]
    let (model, bridge) = try await model(direct, [missing, added], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(bridge.saves[1].track?.name == "NEW SONG" && bridge.saves[1].track?.source == "podcasts")
    #expect(catalog.calls == ["access", "song 42"])
    #expect(model.message?.contains("Added to your library") == false)
}

@Test func onlyOneRecordingWithTheSameTitleAndArtistIsCertain() {
    func song(_ id: String, _ name: String = "New Song", _ artist: String = "New Artist", isrc: String? = nil) -> CatalogSong {
        CatalogSong(id: id, name: name, artist: artist, album: "", duration: 100, isrc: isrc)
    }
    func match(_ songs: [CatalogSong]) -> CatalogMatch { .find(searched, in: songs) }
    #expect(match([song("1", "Other"), song("2", "new  song", "NEW ARTIST")]) == .exact(song("2", "new  song", "NEW ARTIST")))
    #expect(match([song("1", isrc: "A"), song("2", isrc: "A")]) == .exact(song("1", isrc: "A")))
    #expect(match([song("1", isrc: "A"), song("2", isrc: "B")]) == .choose([song("1", isrc: "A"), song("2", isrc: "B")]))
    #expect(match([song("1"), song("2")]) == .choose([song("1"), song("2")]), "Without a recording number it stays open")
    #expect(match([song("1", "New Song (feat. X)", "New Artist & X")]) == .choose([song("1", "New Song (feat. X)", "New Artist & X")]))
    #expect(match([song("1", "New Song", "Karaoke Band"), song("2", "Old Song")]) == .none)
    #expect(match([]) == .none)
}

@Test func onlyADirectAppleMusicLinkHasACatalogueNumber() {
    #expect(direct.catalogID == "42")
    #expect(searched.catalogID == nil)
    for link in ["https://example.test/a?i=42", "https://music.apple.com/ch/album/x/3?i=4x", "https://music.apple.com/ch/album/x/3"] {
        var track = direct
        track.link = link
        #expect(track.catalogID == nil)
    }
}

// Several versions on the Mac.

private func version(_ id: String, _ album: String, _ duration: Double) -> MusicTrack {
    MusicTrack(id: id, name: "New Song", artist: "New Artist", album: album, duration: duration)
}
private let hits = version("L1", "Christmas Hits", 181)
private let single = version("L2", "new song - single", 182.9)

private func open(_ versions: [MusicTrack] = [hits, single], favorites: String = "failed") -> BridgeResponse {
    var response = answer("failed", code: 9001)
    response = BridgeResponse(ok: true, running: nil, playerState: nil, track: nil, favorites: nil, month: nil, created: nil,
        results: [SaveResult(target: "favorites", name: "Favorites", status: favorites, message: nil, code: favorites == "failed" ? 9001 : nil),
                  response.results![1]], error: nil, code: nil, versions: versions, known: versions.map(\.id))
    return response
}
private func saved(_ album: String) -> BridgeResponse {
    var response = added
    response.version = album
    return response
}

@Test @MainActor func appleMusicNamesTheLibraryVersionAndNothingIsAddedToTheLibrary() async throws {
    let catalog = FakeCatalog()
    let (model, bridge) = try await model(direct, [open(), saved("New Song - Single")], catalog: catalog)
    #expect(model.canSave && !model.addsNewSong)
    #expect(model.asksWhichVersion && model.asksForAppleMusic, "The menu announces macOS' prompt")
    #expect(!model.mayNeedChoice && catalog.calls.isEmpty)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(catalog.calls == ["access", "song 42"])
    #expect(bridge.saves.map(\.versionID) == [nil, "L2"])
    #expect(bridge.saves[1].targets == ["favorites", "month"])
    #expect(model.message == "“New Song”\nAdded to Favorites.\nAdded to December 2026.\nVersion: the one on “New Song - Single”.")
    #expect(!model.asksForAppleMusic, "It is asked only once")
}

@Test @MainActor func theVersionFromTheChartIsAddedWhenTheLibraryHasOnlyOthers() async throws {
    let catalog = FakeCatalog()
    let versions = [hits, version("L3", "New Song - Single", 240)]
    let (model, bridge) = try await model(direct, [open(versions), saved("New Song - Single")], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(catalog.calls == ["access", "song 42", "add 42"])
    #expect(bridge.saves[1].track?.source == "catalog" && bridge.saves[1].versionID == nil)
    #expect(bridge.saves[1].known == ["L1", "L3"], "The new copy is told apart from the old ones")
    #expect(model.message?.contains("Added to your library.") == true && model.message?.contains("Version: ") == true)
}

@Test @MainActor func aVersionInEveryPlaylistIsAlreadyAddedWithoutAskingAnyone() async throws {
    let catalog = FakeCatalog()
    var present = answer("alreadyPresent")
    present.versions = [hits, single]
    let (model, bridge) = try await model(direct, [present], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(catalog.calls.isEmpty && bridge.saves.count == 1 && model.choice == nil && !model.isError)
    bridge.inFavorites = true
    bridge.inMonth = true
    model.refresh()
    try await waitUntil { model.snapshot?.month?.contains == true }
    #expect(!model.asksForAppleMusic)
}

@Test @MainActor func withoutPermissionTheVersionsAreShownAndThePickReachesBothPlaylists() async throws {
    let catalog = FakeCatalog()
    catalog.allows = false
    let (model, bridge) = try await model(direct, [open(), saved("Christmas Hits")], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { model.choice != nil }
    #expect(catalog.calls == ["access"] && !model.busy && !model.isError && model.message == nil)
    #expect(model.choice?.options == [.version(hits), .version(single)] && model.choice?.isBetweenVersions == true)
    #expect(model.choice?.note?.contains("isn’t allowed") == true)
    #expect(model.canSave && model.mayNeedChoice, "The next save keeps the menu open for the choice")
    model.choose(.version(hits))
    try await waitUntil { !model.busy }
    #expect(bridge.saves[1].versionID == "L1" && bridge.saves[1].targets == ["favorites", "month"])
    #expect(catalog.calls == ["access"] && !model.isError)
    #expect(model.message?.contains("Added to December 2026.\nVersion: the one on “Christmas Hits”.") == true)
}

@Test(arguments: ["lookup", "another song", "add", "late"]) @MainActor
func whateverAppleMusicCannotSettleBecomesAChoiceBetweenTheVersions(_ problem: String) async throws {
    let catalog = FakeCatalog()
    catalog.songs = [CatalogSong(id: "42", name: "New Song", artist: "New Artist", album: "Elsewhere", duration: 181)]
    var answers = [open()]
    switch problem {
    case "lookup": catalog.lookupError = TuneBarError(message: "No token")
    case "another song": catalog.songs = [CatalogSong(id: "42", name: "Other", artist: "Other", album: "", duration: 1)]
    case "add": catalog.addError = TuneBarError(message: "Apple Music answered 403.")
    default: answers.append(answer("failed", code: 9003))
    }
    let (model, _) = try await model(direct, answers, catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { model.choice != nil }
    #expect(model.choice?.options == [.version(hits), .version(single)] && model.choice?.note != nil && !model.isError)
}

@Test @MainActor func aFailureWhileSavingTheVersionStaysAnError() async throws {
    let (model, _) = try await model(direct, [open()], catalog: FakeCatalog())
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(model.isError && model.choice == nil, "A playlist may have been written, so nothing claims otherwise")
}

@Test @MainActor func withoutADirectLinkATieGoesStraightToTheChoice() async throws {
    let catalog = FakeCatalog()
    let (model, _) = try await model(searched, [open()], catalog: catalog)
    #expect(!model.asksForAppleMusic && model.mayNeedChoice)
    model.save(to: ["favorites", "month"])
    try await waitUntil { model.choice != nil }
    #expect(catalog.calls.isEmpty && model.choice?.note == nil)
}

@Test func theMatchingVersionHasTheSameAlbumAndNearlyTheSameLength() {
    #expect(found.match(in: [hits, single]) == single)
    #expect(found.match(in: [hits, version("L3", "New Song - Single", 184)]) == nil)
    #expect(found.match(in: [single, version("L4", "New Song - Single", 181.3)])?.id == "L4")
    #expect(found.match(in: []) == nil)
}

// What MusicKit logged on 7 December 2026, shortened.
private let unknownClient = CatalogFailure(message: "Failed to request developer token", details: """
    Failed retrieving MusicKit tokens: Error Domain=ICError Code=-8200 "Media API Token Service responded with status code: \
    Not Found (404)." AMSStatusCode=404, AMSServerPayload={ message = "Client not found"; status = 40402; }
    """)
private let offline = CatalogFailure(message: "Failed to request developer token", details: "NSURLErrorDomain -1009")

@Test(arguments: [direct, searched, MusicTrack(id: "podcast:x:1", name: "New Song", artist: "New Artist", album: "", duration: 0, source: "podcasts")])
@MainActor func anAppThatAppleDoesNotKnowYetIsExplainedAndTheSongCanBeOpened(_ track: MusicTrack) async throws {
    let catalog = FakeCatalog()
    catalog.lookupError = unknownClient
    let (model, bridge) = try await model(track, [missing], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(model.isError && model.message?.contains("Apple hasn’t activated TuneBar for Apple Music yet. Nothing was added.") == true)
    #expect(model.message?.contains("open the song in Music") == (track.musicURL != nil))
    #expect(model.songToOpen == (track.musicURL == nil ? nil : track))
    #expect(bridge.saves.count == 1 && !catalog.calls.contains { $0.hasPrefix("add") })
}

@Test @MainActor func anAppThatAppleDoesNotKnowYetStillOffersTheVersions() async throws {
    let catalog = FakeCatalog()
    catalog.lookupError = unknownClient
    let (model, bridge) = try await model(direct, [open(), saved("Christmas Hits")], catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { model.choice != nil }
    #expect(model.choice?.options == [.version(hits), .version(single)] && !model.isError)
    #expect(model.choice?.note == "Apple hasn’t activated TuneBar for Apple Music yet.")
    model.choose(.version(hits))
    try await waitUntil { !model.busy }
    #expect(bridge.saves[1].versionID == "L1" && bridge.saves[1].targets == ["favorites", "month"] && !model.isError)
    #expect(model.songToOpen == nil)
}

@Test(arguments: ["denied", "offline", "not found", "refused", "late", "playlists"]) @MainActor
func everyFailureOnTheWayThroughAppleMusicOffersToOpenTheSong(_ problem: String) async throws {
    let catalog = FakeCatalog()
    var answers = [missing]
    switch problem {
    case "denied": catalog.allows = false
    case "offline": catalog.lookupError = offline
    case "not found": catalog.songs = []
    case "refused": catalog.addError = TuneBarError(message: "Apple Music answered 403.")
    case "late": answers.append(answer("failed", code: 9003))
    default: answers.append(answer("failed"))
    }
    let (model, _) = try await model(direct, answers, catalog: catalog)
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(model.isError && model.songToOpen == direct)
    #expect(model.message?.contains("hasn’t activated") == false, "Only Apple's own answer says that")
    // Seen and closed: the receipt goes, and the button with it.
    let menu = UUID()
    model.menuOpened(menu)
    model.menuClosed(menu)
    #expect(model.message == nil && model.songToOpen == nil)
}

@Test @MainActor func aFailureWithoutAppleMusicOffersNothingToOpen() async throws {
    let (model, _) = try await model(direct, [answer("failed", code: -1712)], catalog: FakeCatalog())
    model.save(to: ["favorites", "month"])
    try await waitUntil { !model.busy }
    #expect(model.isError && model.songToOpen == nil)
}

@Test @MainActor func theCheckAsksForANewTokenAndOneSongAndNothingElse() async {
    let catalog = FakeCatalog()
    catalog.access = .allowed
    let result = await AppleMusicCheck.run(catalog)
    #expect(result.ok && result.text.hasPrefix("ok") && catalog.calls == ["token", "song \(AppleMusicCheck.songID)"])
}

@Test(arguments: [CatalogAccess.notAsked, .denied]) @MainActor
func theCheckNeverPromptsAndDoesNotAskAppleWithoutAccess(_ access: CatalogAccess) async {
    let catalog = FakeCatalog()
    catalog.access = access
    let result = await AppleMusicCheck.run(catalog)
    #expect(!result.ok && result.text.hasPrefix("not allowed") && catalog.calls.isEmpty)
}

@Test @MainActor func theCheckReportsApplesReason() async {
    let catalog = FakeCatalog()
    catalog.access = .allowed
    catalog.tokenError = unknownClient
    let result = await AppleMusicCheck.run(catalog)
    #expect(!result.ok && result.text.hasPrefix("failed") && result.text.contains("Client not found") && catalog.calls == ["token"])
}

@Test func aTokenNeverReachesTheLog() {
    let part = String(repeating: "aB3_", count: 12)
    let failure = CatalogFailure(message: "", details: "before eyJ\(part).\(part).\(part) and \(part)\(part)== after com.example.TuneBar ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    #expect(failure.details == "before [token] and [token] after com.example.TuneBar ABCDEFGHIJKLMNOPQRSTUVWXYZ")
}
