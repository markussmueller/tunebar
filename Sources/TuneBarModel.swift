import AppKit
import Observation
import OSLog
import ServiceManagement

@MainActor
@Observable
final class TuneBarModel {
    var snapshot: BridgeResponse?
    private(set) var busy = false
    private(set) var refreshing = false
    private(set) var ensuringMonth = false
    var message: String?
    var isError = false
    private(set) var connected: Bool
    private(set) var monthName: String
    /// The season's playlist, from 10 November to 31 December; nil otherwise.
    private(set) var christmasName: String?
    private(set) var autoCreate: Bool
    private(set) var showToasts: Bool
    var loginEnabled = SMAppService.mainApp.status == .enabled
    var loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    private(set) var completionSymbol: String?
    /// macOS blocks TuneBar from controlling Music; the menu offers the setting.
    private(set) var permissionDenied = false
    /// Apple Music's answer was not certain: the menu asks which song it is.
    private(set) var choice: SongChoice?

    @ObservationIgnored var onCompletion: ((SaveReceipt) -> Void)?
    @ObservationIgnored var onPreviewToast: (() -> Void)?
    /// Reads and writes use separate helpers: the current song keeps being read
    /// while a save runs, and a click never waits for a read to finish.
    @ObservationIgnored private let bridge: any MusicBridging
    @ObservationIgnored private let writeBridge: any MusicBridging
    /// Adds songs that are not in the library; nil leaves that out.
    @ObservationIgnored private let catalog: (any MusicCatalog)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let musicIsRunning: () -> Bool
    @ObservationIgnored private let podcastsIsRunning: () -> Bool
    @ObservationIgnored private let currentMonth: () -> String
    @ObservationIgnored private let currentChristmas: () -> String?
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var writeTask: Task<Void, Never>?
    /// Counts finished saves and playlist creations. A playlist read that
    /// started before one of them finished shows the state from before it.
    @ObservationIgnored private var finishedWrites = 0
    @ObservationIgnored private var pendingSave: (request: BridgeRequest, chosen: SongOption?)?
    @ObservationIgnored private var pendingRead = false
    @ObservationIgnored private var pendingFullRead = false
    @ObservationIgnored private var pendingConnect = false
    @ObservationIgnored private var pendingMonth: (name: String, explicit: Bool)?
    @ObservationIgnored private var lastEnsuredMonth: String?
    @ObservationIgnored private var pendingChristmas: String?
    @ObservationIgnored private var lastEnsuredChristmas: String?
    @ObservationIgnored private var lastPlaybackCheck: Date?
    @ObservationIgnored private var lastMembershipCheck: Date?
    @ObservationIgnored private var visibleMenus = Set<UUID>()
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var workspaceObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var playbackObserver: MusicPlaybackObserver?
    @ObservationIgnored private var playbackDebounce: Task<Void, Never>?
    /// The song a save receipt in `message` belongs to. The receipt names its
    /// song and stays until the menu has shown it once, also when another song
    /// plays by then: a save in a song's last seconds must still be readable.
    @ObservationIgnored private var receiptTrack: MusicTrack?
    @ObservationIgnored private var receiptSeen = false
    /// A save that needed Apple Music and failed: the menu offers to open the
    /// song in Music, as long as its receipt is shown.
    private(set) var songToOpen: MusicTrack?
    @ObservationIgnored private var usedAppleMusic = false
    /// A menu just opened on a cached song and Music is being asked what plays
    /// now. A click in that moment (well under a second) waits for the answer,
    /// so it saves the song that plays, not one the cache still showed.
    @ObservationIgnored private var openCheckPending = false
    @ObservationIgnored private var heldSave: [String]?
    /// Every save and every new read failure is logged, so a failure can be
    /// traced afterwards: `log show --predicate 'subsystem == "<bundle identifier>"'`.
    @ObservationIgnored private let logger = Logger(subsystem: TuneBarLog.subsystem, category: "Music")
    @ObservationIgnored private var lastLoggedReadFailure: String?
    @ObservationIgnored private var loggedFirstRead = false
    @ObservationIgnored private var lastLoggedPodcastNote: String?
    /// Reading Podcasts uses a private macOS interface. When the helper dies or
    /// hangs on it, reads go on without it and try it again after this time.
    @ObservationIgnored private var podcastsPausedUntil: Date?
    /// The checkmark or warning in the menu bar is a brief confirmation: it
    /// goes back to the note on its own, so TuneBar stays easy to find. Each
    /// new symbol starts its own reset; an older reset finds a newer
    /// generation and does nothing. The continuous clock keeps counting
    /// through sleep, so a reset due during sleep runs right after waking.
    @ObservationIgnored var completionPause: @MainActor () async throws -> Void = {
        try await ContinuousClock().sleep(for: .milliseconds(1800))
    }
    @ObservationIgnored private var completionGeneration = 0
    @ObservationIgnored private var completionReset: Task<Void, Never>?

    var favoritesID: String? { defaults.string(forKey: "favoritesID") }
    /// The playlist behind the heart row. Any name; "Favorites" unless set.
    private(set) var favoritesName: String
    /// Offer "Christmas <year>" from 10 November to 31 December.
    private(set) var christmasEnabled: Bool
    static let defaultFavoritesName = "Favorites"
    var canSave: Bool { connected && !busy && snapshot?.track != nil && snapshot?.running == true
        && (snapshot?.reachable != false || addsNewSong) }
    /// The song on screen is new: saving it also adds it to the library.
    var addsNewSong: Bool { snapshot?.reachable == false && catalog != nil && !appleMusicDenied }
    /// macOS blocks TuneBar from Apple Music, which only a new song needs.
    var appleMusicDenied: Bool { snapshot?.reachable == false && catalog?.access == .denied }
    /// Saving it asks Apple Music which of several versions the episode plays.
    var asksWhichVersion: Bool {
        snapshot?.severalVersions == true && snapshot?.track?.catalogID != nil && catalog != nil
            && !(snapshot?.favorites?.contains == true && snapshot?.month?.contains == true
                 && (christmasName == nil || snapshot?.christmas?.contains == true))
    }
    /// Saving it shows macOS' Apple Music prompt first.
    var asksForAppleMusic: Bool { (addsNewSong || asksWhichVersion) && catalog?.access == .notAsked }
    /// Saving it may need an answer in the menu, so the menu stays open.
    var mayNeedChoice: Bool {
        if snapshot?.severalVersions == true { return !asksWhichVersion || catalog?.access == .denied }
        return addsNewSong && snapshot?.track?.catalogID == nil
    }
    var menuSymbol: String { busy ? "clock" : completionSymbol ?? "music.note.list" }

    init(bridge: any MusicBridging = MusicBridge(), writeBridge: (any MusicBridging)? = nil,
         catalog: (any MusicCatalog)? = nil,
         defaults: UserDefaults = .standard, monitor: Bool = true,
         musicIsRunning: @escaping () -> Bool = {
             !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Music").isEmpty
         }, podcastsIsRunning: @escaping () -> Bool = {
             !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.podcasts").isEmpty
         }, currentMonth: @escaping () -> String = { MonthName.current() },
         currentChristmas: @escaping () -> String? = { ChristmasName.current() }) {
        self.bridge = bridge
        self.writeBridge = writeBridge ?? (bridge is MusicBridge ? MusicBridge() : bridge)
        self.catalog = catalog
        self.defaults = defaults
        self.musicIsRunning = musicIsRunning
        self.podcastsIsRunning = podcastsIsRunning
        self.currentMonth = currentMonth
        self.currentChristmas = currentChristmas
        connected = defaults.bool(forKey: "connected")
        monthName = currentMonth()
        favoritesName = defaults.string(forKey: "favoritesName") ?? Self.defaultFavoritesName
        let christmas = defaults.bool(forKey: "christmasPlaylist")
        christmasEnabled = christmas
        christmasName = christmas ? currentChristmas() : nil
        autoCreate = defaults.object(forKey: "autoCreate") as? Bool ?? true
        showToasts = defaults.object(forKey: "showToasts") as? Bool ?? true
        if monitor { startMonitoring() }
    }

    private func startMonitoring() {
        // One shared timer, not one polling task per window. Player events usually
        // refresh sooner; this backstop also handles missed events and rollover.
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.checkMonth()
                if !self.visibleMenus.isEmpty || self.lastPlaybackCheck.map({ Date.now.timeIntervalSince($0) >= 30 }) != false {
                    self.requestRead(full: false)
                }
            }
        }
        timer?.tolerance = 2
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(center.addObserver(forName: NSWorkspace.didWakeNotification,
            object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.didWake() }
            })
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspaceObservers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                let identifier = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                guard identifier == "com.apple.Music" else { return }
                Task { @MainActor in self?.checkMonth(); self?.requestRead(full: true) }
            })
        }
        playbackObserver = MusicPlaybackObserver { [weak self] in self?.playbackChanged() }
        if connected { requestRead(full: true); checkMonth() }
    }

    func menuOpened(_ identifier: UUID) {
        visibleMenus.insert(identifier)
        showCompletion(nil)
        if !busy, receiptTrack != nil { receiptSeen = true }
        updateLoginState()
        updateMonth()
        // Opening a warm menu renders existing data immediately. Reads never
        // disable save buttons and reopening within two seconds does no work.
        // A song that could not be saved may have been added in Music since.
        let recheck = membershipExpired || snapshot?.reachable == false
        if recheck || lastPlaybackCheck.map({ Date.now.timeIntervalSince($0) < freshFor }) != true {
            requestRead(full: snapshot == nil || recheck)
            openCheckPending = pendingRead || readTask != nil
        }
    }

    func menuClosed(_ identifier: UUID) {
        visibleMenus.remove(identifier)
        if visibleMenus.isEmpty, receiptSeen, !busy, receiptTrack != nil { clearReceipt() }
    }

    private func clearReceipt() {
        receiptTrack = nil
        songToOpen = nil
        receiptSeen = false
        message = nil
        isError = false
    }

    func playbackChanged() {
        playbackDebounce?.cancel()
        playbackDebounce = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.refreshPlayback()
        }
    }

    /// After sleep the menu bar shows the note again, whatever was left.
    func didWake() {
        showCompletion(nil)
        checkMonth()
        requestRead(full: true)
    }

    /// The only place that sets the menu bar's completion symbol. A symbol
    /// resets itself after `completionPause`; nil clears it at once.
    private func showCompletion(_ symbol: String?) {
        completionGeneration += 1
        completionReset?.cancel()
        completionReset = nil
        completionSymbol = symbol
        guard symbol != nil else { return }
        let generation = completionGeneration
        let pause = completionPause
        completionReset = Task { [weak self] in
            try? await pause()
            guard let self, self.completionGeneration == generation else { return }
            self.completionSymbol = nil
            self.completionReset = nil
        }
    }

    func refresh(connect: Bool = false) { requestRead(full: true, connect: connect) }
    func refreshPlayback() { requestRead(full: false) }

    private var membershipExpired: Bool {
        lastMembershipCheck.map { Date.now.timeIntervalSince($0) >= 60 } ?? true
    }

    private func requestRead(full: Bool, connect: Bool = false) {
        updateMonth()
        guard connected || connect else { return }
        pendingRead = true
        pendingFullRead = pendingFullRead || full
        pendingConnect = pendingConnect || connect
        startReads()
    }

    @discardableResult
    func save(to targets: [String]) -> Bool {
        guard canSave, let track = snapshot?.track else { return false }
        if openCheckPending {
            heldSave = targets
            busy = true
            showCompletion(nil)
            receiptTrack = nil
            songToOpen = nil
            receiptSeen = false
            message = "Saving… You can close this menu."
            isError = false
            return true
        }
        let clickedMonth = currentMonth()
        let clickedChristmas = season()
        guard clickedMonth == monthName, clickedChristmas == christmasName,
              clickedChristmas != nil || !targets.contains("christmas") else {
            message = clickedMonth == monthName
                ? "The playlists have changed. Check their names, then save again."
                : "A new month has started. Check the playlist name, then save again."
            isError = false
            refresh()
            return false
        }
        busy = true
        showCompletion(nil)
        receiptTrack = nil
        songToOpen = nil
        receiptSeen = false
        message = "Saving “\(track.name)”… You can close this menu."
        isError = false
        // The song on screen at the click is the song that gets saved, by its
        // ID. Whatever Music plays by the time the helper runs does not matter.
        choice = nil
        pendingSave = (BridgeRequest(command: "add", monthName: clickedMonth,
            favoritesID: favoritesID, track: track, targets: targets, christmasName: clickedChristmas, favoritesName: favoritesName), nil)
        startWrites()
        return true
    }

    /// Finishes the save that asked which song it is.
    func choose(_ song: SongOption) {
        guard !busy, let choice, choice.options.contains(song) else { return }
        self.choice = nil
        busy = true
        showCompletion(nil)
        message = "Saving “\(song.name)”… You can close this menu."
        isError = false
        pendingSave = (choice.request, song)
        startWrites()
    }

    func cancelChoice() { choice = nil }

    func checkMonth(force: Bool = false) {
        updateMonth()
        guard connected, autoCreate || force, musicIsRunning() else { return }
        if force || lastEnsuredMonth != monthName {
            pendingMonth = (monthName, force || pendingMonth?.explicit == true)
        }
        if let christmasName, force || lastEnsuredChristmas != christmasName {
            pendingChristmas = christmasName
            if force { lastEnsuredChristmas = nil }
        }
        if pendingMonth != nil || pendingChristmas != nil { startWrites() }
    }

    private func updateMonth() {
        let latest = currentMonth()
        if latest != monthName {
            monthName = latest
            lastMembershipCheck = nil
            snapshot = snapshot?.withMonth(nil)
            pendingFullRead = true
        }
        let season = season()
        if season != christmasName {
            christmasName = season
            lastMembershipCheck = nil
            snapshot = snapshot?.withChristmas(nil)
            pendingFullRead = true
        }
    }

    /// The season's playlist name now, when the option is on.
    private func season() -> String? { christmasEnabled ? currentChristmas() : nil }

    private func startWrites() {
        guard writeTask == nil else { return }
        // The model owns this task. Closing either window cannot cancel a save.
        writeTask = Task { await drainWrites() }
    }

    /// Saves and playlist creation never overlap (two creations would make two
    /// month playlists). A click goes ahead of queued maintenance.
    private func drainWrites() async {
        while true {
            if let save = pendingSave {
                pendingSave = nil
                await performSave(save.request, chosen: save.chosen)
            } else if let month = pendingMonth {
                pendingMonth = nil
                if month.explicit || lastEnsuredMonth != month.name {
                    await ensureMonth(month.name, explicit: month.explicit)
                }
            } else if let christmas = pendingChristmas {
                pendingChristmas = nil
                if lastEnsuredChristmas != christmas { await ensureChristmas(christmas) }
            } else { break }
        }
        writeTask = nil
    }

    private func startReads() {
        guard readTask == nil else { return }
        readTask = Task { await drainReads() }
    }

    /// Reads run beside a save, one at a time, repeated requests combined.
    private func drainReads() async {
        while pendingRead {
            let full = pendingFullRead
            let connect = pendingConnect
            pendingRead = false
            pendingFullRead = false
            pendingConnect = false
            await read(full: full, connect: connect)
            openCheckPending = false
            releaseHeldSave()
        }
        readTask = nil
    }

    /// The song on screen is confirmed (or Music did not answer): do the save
    /// that was clicked while the menu was still opening.
    private func releaseHeldSave() {
        guard let targets = heldSave else { return }
        heldSave = nil
        busy = false
        if save(to: targets) { return }
        if message == nil || message == "Saving… You can close this menu." {
            message = snapshot?.reachable == false
                ? "“\(snapshot?.track?.name ?? "This song")” is not in your library. Nothing was saved."
                : "No song is playing in Music, so nothing was saved."
            isError = true
        }
        showCompletion("exclamationmark.circle")
        logger.error("Save not started: \(self.message ?? "no song", privacy: .public)")
    }

    private func read(full: Bool, connect: Bool) async {
        let musicRuns = musicIsRunning()
        let episodes = episodesFolder(musicRuns: musicRuns)
        guard musicRuns || episodes != nil else { showMusicClosed(connect: connect); return }
        refreshing = true
        defer { refreshing = false }
        let requestedMonth = monthName
        let requestedChristmas = christmasName
        let writesAtStart = finishedWrites
        do {
            let result = try await readMusic(BridgeRequest(command: full ? "snapshot" : "nowPlaying",
                monthName: requestedMonth, favoritesID: favoritesID, episodes: episodes,
                christmasName: requestedChristmas, favoritesName: favoritesName), musicRuns: musicRuns)
            try requireSuccess(result)
            guard currentMonth() == requestedMonth, season() == requestedChristmas else {
                requestRead(full: true); return
            }
            logPodcastNote(result)
            guard musicRuns || result.track != nil else { showMusicClosed(connect: connect); return }
            lastPlaybackCheck = .now
            // A save finished while this read was on its way: its playlist
            // state is from before the save. Keep only the song and read again.
            let overtaken = full && writesAtStart != finishedWrites
            permissionDenied = false
            if !loggedFirstRead {
                loggedFirstRead = true
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
                logger.notice("TuneBar \(version, privacy: .public) reads Music: \(result.running == true ? "running" : "closed", privacy: .public), \(result.track == nil ? "no song" : "a song is selected", privacy: .public)")
            }
            if lastLoggedReadFailure != nil {
                lastLoggedReadFailure = nil
                logger.notice("Reading Music works again")
            }
            if full && !overtaken {
                snapshot = result
                lastMembershipCheck = .now
                // Also replaces an ID that no longer exists (new Mac, rebuilt
                // library) with the one the helper found by exact name.
                if result.favorites?.exists == true, let id = result.favorites?.id, id != favoritesID {
                    logger.notice("Favorites playlist ID stored: \(id, privacy: .public)")
                    defaults.set(id, forKey: "favoritesID")
                }
            } else {
                let changed = snapshot?.track != result.track
                if changed, let track = result.track {
                    logger.notice("Now playing: “\(track.name, privacy: .public)” by \(track.artist, privacy: .public)")
                }
                snapshot = result.mergingPlaylists(from: snapshot, sameTrack: !changed)
                if changed { lastMembershipCheck = nil }
                if overtaken || (result.track != nil && !visibleMenus.isEmpty && (changed || membershipExpired)) {
                    pendingRead = true
                    pendingFullRead = true
                }
            }
            connected = true
            defaults.set(true, forKey: "connected")
            if connect && !busy { message = "Connected to Apple Music."; isError = false }
            if !busy { checkMonth() }
        } catch {
            // A transient refresh failure must not blank a usable cached menu or
            // overwrite a save receipt. The write still validates the exact song.
            // A missing permission is not transient: say so until it is fixed.
            let denied = (error as? TuneBarError)?.code == TuneBarError.notAuthorized
            permissionDenied = denied
            if lastLoggedReadFailure != error.localizedDescription {
                lastLoggedReadFailure = error.localizedDescription
                logger.error("Reading Music failed: \(error.localizedDescription, privacy: .public)")
            }
            // A song that could not be confirmed for a while is not shown as
            // playing any longer: the header never keeps a stale song.
            let stale = lastPlaybackCheck.map { Date.now.timeIntervalSince($0) >= staleAfter } ?? false
            if stale {
                snapshot = nil
                lastMembershipCheck = nil
            }
            if connect || ((snapshot == nil || denied) && !busy && receiptTrack == nil) { show(error) }
        }
    }

    private func showMusicClosed(connect: Bool) {
        snapshot = nil
        lastPlaybackCheck = .now
        lastMembershipCheck = nil
        if connect { message = "Open Apple Music and play a song."; isError = false }
    }

    /// Song lists for podcast episodes are optional: the folder is named in the
    /// `episodeSongsFolder` default and has one "<episode id>.json" per episode.
    /// Without that folder TuneBar never looks at Podcasts.
    /// Podcasts is looked at inside the reads TuneBar does anyway. With Music
    /// closed there are none, and nothing can be saved, so then only an open
    /// menu asks.
    private func episodesFolder(musicRuns: Bool) -> String? {
        guard podcastsIsRunning(), musicRuns || (connected && !visibleMenus.isEmpty),
              podcastsPausedUntil.map({ $0 <= .now }) != false,
              let folder = defaults.string(forKey: "episodeSongsFolder"), !folder.isEmpty else { return nil }
        return (folder as NSString).expandingTildeInPath
    }

    /// A helper that fails while looking at Podcasts is asked again without it,
    /// so TuneBar then behaves as if Podcasts were closed.
    private func readMusic(_ request: BridgeRequest, musicRuns: Bool) async throws -> BridgeResponse {
        do {
            return try await bridge.execute(request)
        } catch where request.episodes != nil {
            podcastsPausedUntil = .now.addingTimeInterval(300)
            logger.error("Reading with Podcasts failed, going on without it: \(error.localizedDescription, privacy: .public)")
            guard musicRuns else {
                return BridgeResponse(ok: true, running: false, playerState: "stopped", track: nil, favorites: nil,
                    month: nil, created: nil, results: nil, error: nil, code: nil)
            }
            var plain = request
            plain.episodes = nil
            return try await bridge.execute(plain)
        }
    }

    private func logPodcastNote(_ result: BridgeResponse) {
        guard result.podcastNote != lastLoggedPodcastNote else { return }
        lastLoggedPodcastNote = result.podcastNote
        if let note = result.podcastNote { logger.notice("Podcasts: \(note, privacy: .public)") }
    }

    /// A song read this recently is shown on opening without asking Music again.
    @ObservationIgnored var freshFor: TimeInterval = 2

    /// How long a cached song survives failing reads.
    @ObservationIgnored var staleAfter: TimeInterval = 45

    private func performSave(_ request: BridgeRequest, chosen: SongOption?) async {
        guard let track = request.track else { busy = false; return }
        let targets = (request.targets ?? []).joined(separator: "+")
        logger.notice("Save started: “\(track.name, privacy: .public)” by \(track.artist, privacy: .public) to \(targets, privacy: .public)")
        let started = Date.now
        usedAppleMusic = false
        let receipt: SaveReceipt
        do {
            let (result, addedToLibrary) = try await save(track, request, chosen: chosen)
            receipt = try SaveReceipt(track: track, results: result.results ?? [], targets: request.targets ?? [],
                                      addedToLibrary: addedToLibrary, version: result.version)
            // Apply verified results locally; a second library scan is not part
            // of the save's critical path. Never mark a different song as saved.
            if snapshot?.track == track {
                snapshot = snapshot?.applying(receipt.results, monthName: request.monthName)
            }
        } catch let open as SongChoice {
            choice = open
            busy = false
            message = nil
            logger.notice("Save waits for a choice between \(open.options.count, privacy: .public) \(open.isBetweenVersions ? "versions" : "songs", privacy: .public): \(open.note ?? "no certain match", privacy: .public)")
            if visibleMenus.isEmpty {
                showCompletion("exclamationmark.circle")
                if showToasts {
                    onCompletion?(SaveReceipt(track: track, title: open.isBetweenVersions ? "Which version is it?" : "Which song is it?",
                        error: "Open TuneBar and pick the right one. Nothing was added yet."))
                }
            }
            return
        } catch {
            if (error as? TuneBarError)?.code == TuneBarError.notAuthorized { permissionDenied = true }
            receipt = SaveReceipt(track: track, error: error.localizedDescription)
        }
        let seconds = String(format: "%.1f", Date.now.timeIntervalSince(started))
        let outcome = receipt.detail.replacingOccurrences(of: "\n", with: " | ")
        if receipt.isError {
            logger.error("Save failed after \(seconds, privacy: .public) s: \(outcome, privacy: .public)")
        } else {
            logger.notice("Save finished in \(seconds, privacy: .public) s: \(outcome, privacy: .public)")
        }
        finishedWrites += 1
        busy = false
        isError = receipt.isError
        message = receipt.message
        receiptTrack = track
        songToOpen = receipt.isError && usedAppleMusic && track.musicURL != nil ? track : nil
        receiptSeen = !visibleMenus.isEmpty
        showCompletion(receipt.isError ? "exclamationmark.circle" : "checkmark.circle")
        if showToasts { onCompletion?(receipt) }
        // After a failed or unconfirmed save, and whenever the menu is open,
        // read the playlists again, so the rows show what is really in them.
        requestRead(full: receipt.isError || !visibleMenus.isEmpty)
    }

    private func isMissingFromLibrary(_ result: BridgeResponse) -> Bool {
        guard let results = result.results, !results.isEmpty else { return false }
        return results.allSatisfy { $0.code == TuneBarError.notInLibrary }
    }

    private func execute(_ request: BridgeRequest) async throws -> BridgeResponse {
        let result = try await writeBridge.execute(request)
        try requireSuccess(result)
        return result
    }

    /// The helper saves what it can be certain about. A song that is not on this
    /// Mac, and an episode's song with several versions, go to Apple Music: the
    /// number in the episode's link names the exact one.
    private func save(_ track: MusicTrack, _ request: BridgeRequest, chosen: SongOption?) async throws -> (BridgeResponse, addedToLibrary: Bool) {
        var request = request
        var chosenSong: CatalogSong?
        switch chosen {
        case .version(let version): request.versionID = version.id
        case .catalog(let song): chosenSong = song
        case nil: break
        }
        let first = try await execute(request)
        let versions = first.openVersions
        guard versions != nil || isMissingFromLibrary(first) else { return (first, false) }
        /// With versions at hand, whatever Apple Music can't settle is the user's pick.
        func pick(_ note: String?) -> SongChoice? {
            versions.map { SongChoice(request: request, track: track, options: $0.map(SongOption.version), note: note) }
        }
        guard let catalog, chosenSong != nil || track.catalogID != nil || versions == nil else {
            if let choice = pick(nil) { throw choice }
            return (first, false)
        }
        usedAppleMusic = true
        guard await catalog.requestAccess() else {
            throw pick("TuneBar isn’t allowed to ask Apple Music which one it is.") ?? TuneBarError(message: "“\(track.name)” is new to your library, and TuneBar is not allowed to use Apple Music. Allow it in System Settings → Privacy & Security → Media & Apple Music, then save again. Nothing was added.") as any Error
        }
        let song: CatalogSong
        do {
            song = if let chosenSong { chosenSong } else { try await find(track, request, catalog: catalog) }
        } catch {
            let notActivated = (error as? TuneBarError)?.code == TuneBarError.notActivated
            guard let choice = pick(notActivated ? Self.notActivated : "Apple Music couldn’t tell which one it is.") else { throw error }
            logger.error("Apple Music did not name the version: \((error as? SongChoice).map { _ in "another title" } ?? error.localizedDescription, privacy: .public)")
            throw choice
        }
        if let version = song.match(in: versions ?? []) {
            request.versionID = version.id
            return (try await execute(request), false)
        }
        do {
            return try await add(song, for: track, request, known: first.known ?? [], catalog: catalog)
        } catch let failure as NotAdded {
            // Only Apple Music's part failed and no playlist was touched.
            guard let choice = pick("Apple Music couldn’t add the version the episode plays.") else {
                throw TuneBarError(message: failure.message)
            }
            logger.error("The episode’s version was not added: \(failure.message, privacy: .public)")
            throw choice
        }
    }

    /// Apple Music did not bring the song into the library; nothing was written
    /// to a playlist.
    private struct NotAdded: Error { let message: String }

    /// Music's scripting can't add a song it does not play. Apple Music adds it
    /// to the library; the helper then waits for that copy and puts it into the
    /// playlists, with the same checks as for every other song.
    private func add(_ song: CatalogSong, for track: MusicTrack, _ request: BridgeRequest, known: [String],
                     catalog: any MusicCatalog) async throws -> (BridgeResponse, addedToLibrary: Bool) {
        var retry = request
        if known.isEmpty, song.name != track.name || song.artist != track.artist {
            // Apple Music spells it differently: the library may have it that way.
            retry.track = MusicTrack(id: track.id, name: song.name, artist: song.artist, album: "", duration: 0,
                                     source: track.source, link: track.link)
            let spelled = try await execute(retry)
            if let versions = spelled.openVersions {
                guard let version = song.match(in: versions) else {
                    throw SongChoice(request: retry, track: track, options: versions.map(SongOption.version))
                }
                retry.versionID = version.id
                return (try await execute(retry), false)
            }
            if !isMissingFromLibrary(spelled) { return (spelled, false) }
        }
        logger.notice("Adding Apple Music song \(song.id, privacy: .public) to the library")
        do {
            try await catalog.addToLibrary(id: song.id)
        } catch {
            if let refused = notActivated(error, track) { throw NotAdded(message: refused.message) }
            throw NotAdded(message: "Apple Music did not confirm adding “\(song.name)” to your library (\(error.localizedDescription)). Nothing was added to your playlists.")
        }
        retry.known = known
        retry.track = MusicTrack(id: "catalog:\(song.id)", name: song.name, artist: song.artist, album: song.album,
                                 duration: song.duration, source: "catalog")
        let result = try await execute(retry)
        if let late = result.results?.first(where: { $0.code == TuneBarError.notArrived }) {
            throw NotAdded(message: late.message ?? "The song has not appeared in your library yet. Nothing was added to your playlists.")
        }
        return (result, result.inLibrary == true)
    }

    private static let notActivated = "Apple hasn’t activated TuneBar for Apple Music yet."

    /// The error for a TuneBar that Apple does not know yet. Logs Apple's
    /// reason for this and every other failure.
    private func notActivated(_ error: any Error, _ track: MusicTrack) -> TuneBarError? {
        guard let failure = error as? CatalogFailure else { return nil }
        logger.error("Apple Music failed: \(failure.details, privacy: .public)")
        guard failure.isNotActivated else { return nil }
        let meanwhile = track.musicURL == nil ? "" : " You can open the song in Music meanwhile."
        return TuneBarError(message: "\(Self.notActivated) Nothing was added.\(meanwhile)", code: TuneBarError.notActivated)
    }

    private func find(_ track: MusicTrack, _ request: BridgeRequest, catalog: any MusicCatalog) async throws -> CatalogSong {
        let songs: [CatalogSong]
        do {
            if let id = track.catalogID {
                songs = try await catalog.song(id: id).map { [$0] } ?? []
            } else {
                songs = try await catalog.search("\(track.name) \(track.artist)")
            }
        } catch {
            if let refused = notActivated(error, track) { throw refused }
            throw TuneBarError(message: "Apple Music could not be asked for “\(track.name)” (\(error.localizedDescription)). Nothing was added.")
        }
        // A direct link names one song. If that one is called something else,
        // The user sees it before it is added.
        switch CatalogMatch.find(track, in: songs) {
        case .exact(let song): return song
        case .choose(let songs): throw SongChoice(request: request, track: track, options: songs.map(SongOption.catalog))
        case .none where track.catalogID != nil && !songs.isEmpty:
            throw SongChoice(request: request, track: track, options: songs.map(SongOption.catalog))
        case .none:
            throw TuneBarError(message: "Apple Music has no song “\(track.name)” by \(track.artist) that TuneBar could find. Nothing was added.")
        }
    }

    private func ensureMonth(_ name: String, explicit: Bool) async {
        guard name == currentMonth(), musicIsRunning(), autoCreate || explicit else { return }
        ensuringMonth = true
        defer { ensuringMonth = false }
        do {
            let result = try await writeBridge.execute(BridgeRequest(command: "ensureMonth", monthName: name))
            finishedWrites += 1
            try requireSuccess(result)
            guard result.month?.exists == true else { return }
            lastEnsuredMonth = name
            // Maintenance never replaces a pending click's saving message.
            if !busy && (result.created == true || explicit) {
                message = result.created == true ? "Created \(name)." : "\(name) is ready."
                isError = false
            }
            requestRead(full: true)
        } catch {
            logger.error("Ensuring \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            if !busy { show(error) }
        }
    }

    /// The season's playlist is there from its first day, like the month's.
    private func ensureChristmas(_ name: String) async {
        guard name == season(), musicIsRunning() else { return }
        do {
            let result = try await writeBridge.execute(BridgeRequest(command: "ensureChristmas",
                monthName: monthName, christmasName: name))
            finishedWrites += 1
            try requireSuccess(result)
            guard result.christmas?.exists == true else { return }
            lastEnsuredChristmas = name
            if !busy && result.created == true {
                message = "Created \(name)."
                isError = false
            }
            requestRead(full: true)
        } catch {
            logger.error("Ensuring \(name, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            if !busy { show(error) }
        }
    }

    func setAutoCreate(_ value: Bool) {
        autoCreate = value
        defaults.set(value, forKey: "autoCreate")
        if value { checkMonth() }
    }

    func setChristmasEnabled(_ value: Bool) {
        christmasEnabled = value
        defaults.set(value, forKey: "christmasPlaylist")
        updateMonth()
        requestRead(full: true)
        checkMonth()
    }

    /// Another playlist takes the heart row: forget the old one's ID and look
    /// the new name up in Music.
    func setFavoritesName(_ value: String) {
        let name = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != favoritesName, !busy else { return }
        favoritesName = name
        defaults.set(name, forKey: "favoritesName")
        defaults.removeObject(forKey: "favoritesID")
        snapshot = snapshot?.withFavorites(nil)
        lastMembershipCheck = nil
        requestRead(full: true)
    }

    func setShowToasts(_ value: Bool) {
        showToasts = value
        defaults.set(value, forKey: "showToasts")
    }

    func setLaunchAtLogin(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            updateLoginState()
            if loginNeedsApproval { message = "Allow TuneBar in System Settings → General → Login Items."; isError = false }
        } catch {
            updateLoginState()
            show(TuneBarError(message: "Could not change launch at login. Keep TuneBar in Applications, then try again. \(error.localizedDescription)"))
        }
    }

    func updateLoginState() {
        loginEnabled = SMAppService.mainApp.status == .enabled
        loginNeedsApproval = SMAppService.mainApp.status == .requiresApproval
    }

    /// Opens the song's page. Adding it there is up to the user; TuneBar saves
    /// nothing here and claims nothing.
    func openInMusic(_ track: MusicTrack) {
        if let url = track.musicURL { NSWorkspace.shared.open(url) }
    }

    func openMusic() { NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Music.app")) }
    func reconnectPlaylist() {
        guard !busy, !refreshing else { return }
        defaults.removeObject(forKey: "favoritesID")
        snapshot = nil
        refresh(connect: true)
    }
    func openPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") { NSWorkspace.shared.open(url) }
    }
    func openAppleMusicPrivacy() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Media") { NSWorkspace.shared.open(url) }
    }
    private func requireSuccess(_ response: BridgeResponse) throws {
        guard response.ok else {
            throw TuneBarError(message: response.error ?? "Apple Music could not finish this action.", code: response.code)
        }
    }
    private func show(_ error: Error) { message = error.localizedDescription; isError = true }
}

/// Music's notification is only an invalidation hint: ignore its untrusted
/// payload and query the scripting API. Timed/on-open reads remain a backstop.
@MainActor
private final class MusicPlaybackObserver: NSObject {
    private let changed: () -> Void
    init(changed: @escaping () -> Void) {
        self.changed = changed
        super.init()
        for name in ["com.apple.Music.playerInfo", "com.apple.iTunes.playerInfo"] {
            DistributedNotificationCenter.default().addObserver(self, selector: #selector(playerChanged),
                name: Notification.Name(name), object: nil, suspensionBehavior: .deliverImmediately)
        }
    }
    @objc private func playerChanged(_ notification: Notification) { changed() }
    deinit { DistributedNotificationCenter.default().removeObserver(self) }
}
