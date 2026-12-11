/*
 * TuneBar's deliberately small Apple Music boundary.
 *
 * osascript calls run() with one JSON argument and receives one JSON string.
 * The core is dependency-injected so its safety rules can be tested without
 * opening Music or changing a real library.
 */

var MUSIC_BUNDLE_ID = "com.apple.Music";
// The playlist every favourite goes to, unless the app names another.
var DEFAULT_FAVORITES_NAME = "Favorites";
var MONTH_NAME_PATTERN = /^(January|February|March|April|May|June|July|August|September|October|November|December) [0-9]{4}$/;
// The season's playlist, offered from 10 November to 31 December. The app
// decides when; the helper only accepts this exact shape of name.
var CHRISTMAS_NAME_PATTERN = /^Christmas [0-9]{4}$/;
var MAX_TEXT_LENGTH = 300;
var MAX_ERROR_LENGTH = 700;
var PODCASTS_BUNDLE_ID = "com.apple.podcasts";
// An episode has a song list when the folder holds "<episode id>.json". Only an
// ID that is a plain file name is looked up, so it cannot leave the folder.
var CHART_EPISODE_PATTERN = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
var DIRECT_LINK_PATTERN = /[?&]i=[0-9]+(&|$)/;
var APPLE_MUSIC_LINK_PATTERN = /^https:\/\/music\.apple\.com\/[^\s"<>\\]+$/;
// The longest entry that ran into a normal next song was 482 seconds. An
// entry without a next song for longer means the recorder missed songs, so
// TuneBar stops naming that song instead of showing it for an hour.
var LONGEST_SONG_SECONDS = 600;

// TuneBar's own code, outside Apple's error numbers.
// Several versions fit; the answer lists them in `versions`.
var SEVERAL_VERSIONS = 9001;
// Music cannot add the episode's song itself: the app asks Apple Music.
var NOT_IN_LIBRARY = 9002;
// Apple Music accepted the song, but Music does not show it yet.
var NOT_ARRIVED = 9003;

function BridgeError(message, code) {
  this.name = "BridgeError";
  this.message = boundedText(message, MAX_ERROR_LENGTH);
  if (typeof code === "number" && isFinite(code)) {
    this.code = code;
  }
}
BridgeError.prototype = Object.create(Error.prototype);
BridgeError.prototype.constructor = BridgeError;

function boundedText(value, limit) {
  var text = value === null || value === undefined ? "" : String(value);
  if (text.length <= limit) return text;
  return text.slice(0, Math.max(0, limit - 1)) + "…";
}

// JXA reports an Apple Event failure as an Error with `errorNumber`; Music's
// own wording ("Message not understood.") says nothing a person can act on.
var APPLE_EVENT_MESSAGES = {
  "-1743": "TuneBar is not allowed to control Music. Allow it in System Settings → Privacy & Security → Automation, switch on Music for TuneBar, then try again.",
  "-1712": "Music did not answer in time. It may be busy or showing a dialog. Check Music, then try again.",
  "-600": "Apple Music is not running.",
  "-609": "Music quit or restarted during this action. Check the playlists before retrying.",
  "-1708": "Music does not support this action for this song.",
  "-1728": "Music could not find the song or playlist any more. Refresh, then try again.",
  "-1719": "Music could not find the song or playlist any more. Refresh, then try again."
};

function errorCode(error) {
  if (!error) return null;
  var candidates = [error.code, error.errorNumber, error.number];
  for (var index = 0; index < candidates.length; index += 1) {
    if (typeof candidates[index] === "number" && isFinite(candidates[index])) return candidates[index];
  }
  return null;
}

function errorMessage(error) {
  if (!error) return "Unknown Apple Music error.";
  var code = errorCode(error);
  if (!(error instanceof BridgeError) && code !== null && APPLE_EVENT_MESSAGES[String(code)]) {
    return APPLE_EVENT_MESSAGES[String(code)];
  }
  var text = boundedText(error.message || error.toString(), MAX_ERROR_LENGTH);
  return code !== null && !(error instanceof BridgeError) ? boundedText(text + " (Music error " + code + ")", MAX_ERROR_LENGTH) : text;
}

function errorResult(error) {
  var result = { ok: false, error: errorMessage(error) };
  var code = errorCode(error);
  if (code !== null) result.code = code;
  return result;
}

function cleanID(value) {
  var id = boundedText(value, 128).trim();
  return id && !/^0+$/.test(id) ? id : "";
}

function cleanTrackData(track) {
  if (!track) return null;
  var duration = Number(track.duration);
  var data = {
    id: cleanID(track.id),
    name: boundedText(track.name, MAX_TEXT_LENGTH),
    artist: boundedText(track.artist, MAX_TEXT_LENGTH),
    album: boundedText(track.album, MAX_TEXT_LENGTH),
    duration: isFinite(duration) && duration >= 0 ? duration : 0
  };
  // The playlist the song was playing from. A song that is not in the library
  // can still be found there by its ID after Music has moved on.
  var playlistID = cleanID(track.playlistID);
  if (playlistID) data.playlistID = playlistID;
  if (track.source === "podcasts") {
    data.source = "podcasts";
    if (APPLE_MUSIC_LINK_PATTERN.test(track.link)) data.link = boundedText(track.link, 1000);
  }
  // A song the app has just added to the library through Apple Music, with the
  // catalogue's own title, artist, album and duration.
  if (track.source === "catalog") data.source = "catalog";
  return data;
}

// "é" can be one character or "e" plus a combining accent. Both are the same
// text, and a process argument on macOS arrives in the second form: comparing
// them as raw strings made every accented song look like "another song"
// (16 November 2026).
function sameText(left, right) {
  left = left === null || left === undefined ? "" : String(left);
  right = right === null || right === undefined ? "" : String(right);
  return left === right || left.normalize("NFC") === right.normalize("NFC");
}

function validateMonthName(value) {
  var monthName = boundedText(value, 64);
  if (!MONTH_NAME_PATTERN.test(monthName)) {
    throw new BridgeError("Invalid month playlist name.");
  }
  return monthName;
}

// Null outside the season: the app then sends no name.
function validateChristmasName(value) {
  if (value === null || value === undefined) return null;
  var name = boundedText(value, 64);
  if (!CHRISTMAS_NAME_PATTERN.test(name)) {
    throw new BridgeError("Invalid Christmas playlist name.");
  }
  return name;
}

function favoritesNameOf(request) {
  if (request.favoritesName === null || request.favoritesName === undefined) return DEFAULT_FAVORITES_NAME;
  var name = boundedText(request.favoritesName, 200).trim();
  if (!name || typeof request.favoritesName !== "string") throw new BridgeError("Invalid favorites playlist name.");
  return name;
}

function validateExpectedTrack(value) {
  if (!value || typeof value !== "object") {
    throw new BridgeError("The selected track is missing.");
  }
  var track = cleanTrackData(value);
  if (!track.id || !track.name) {
    throw new BridgeError("The selected track does not have a stable Music ID and name.");
  }
  return track;
}

function sameTrack(left, right) {
  if (!left || !right) return false;
  if (left.id !== right.id || !sameText(left.name, right.name) || !sameText(left.artist, right.artist) ||
      !sameText(left.album, right.album)) {
    return false;
  }
  return Math.abs(Number(left.duration) - Number(right.duration)) <= 0.25;
}

function sameRecordingMetadata(left, right) {
  return left && right && sameText(left.name, right.name) && sameText(left.artist, right.artist) &&
    sameText(left.album, right.album) && left.duration > 0 && right.duration > 0 &&
    Math.abs(left.duration - right.duration) <= 0.5;
}

// Live radio reports a song without a duration (and sometimes without an
// album), so the exact recording match above cannot apply to it.
function isDurationlessStream(track) {
  return Boolean(track && track.name && track.artist && !(Number(track.duration) > 0));
}

function sameTitleAndArtist(left, right) {
  return Boolean(left && right && sameText(left.name, right.name) && sameText(left.artist, right.artist));
}

// What a click on a song without a length (an episode's song, live radio) can
// mean: the same title and artist, and the same album when the radio names one.
// Another album is another recording (15 November 2026).
function matchesWithoutLength(records, expected) {
  return records.filter(function (record) {
    return sameTitleAndArtist(record.data, expected) && (!expected.album || sameText(record.data.album, expected.album));
  });
}

function byID(left, right) {
  return left.data.id < right.data.id ? -1 : left.data.id > right.data.id ? 1 : 0;
}

// Albums that are clearly not the version a chart show or a radio station plays.
var OTHER_VERSION_ALBUM = /\b(live (at|from|in|on)|unplugged|remix(es|ed)?|karaoke|instrumentals?)\b|[(\[]live\b|\blive[)\]]|[-–—:] live\b/i;

// One record for the song, or `open` with the versions when only the user or
// Apple Music can tell. Copies of one recording (same album, same length) are
// one version, and the one with the lowest ID stands for them, every time.
// `ids` are all matches: a playlist that has any of them has the song.
function settleVersions(matches, expected) {
  if (!matches.length) return null;
  var ids = matches.map(function (record) { return record.data.id; });
  function settled(record, album) {
    var result = { handle: record.handle, data: record.data, ids: ids };
    if (album) result.version = album;
    return result;
  }
  var picked = matches.filter(function (record) { return expected.versionID && record.data.id === expected.versionID; });
  if (picked.length) return settled(picked[0], picked[0].data.album);
  var versions = [];
  matches.slice().sort(byID).forEach(function (record) {
    if (!versions.some(function (other) { return sameRecordingMetadata(other.data, record.data); })) versions.push(record);
  });
  if (versions.length === 1) return settled(versions[0]);
  // A link to the song decides: the app asks Apple Music which album it is on.
  if (!DIRECT_LINK_PATTERN.test(expected.link || "")) {
    var usual = versions.filter(function (record) { return !OTHER_VERSION_ALBUM.test(record.data.album); });
    if (usual.length === 1) return settled(usual[0], usual[0].data.album);
  }
  return { open: versions, ids: ids };
}

// The match whose length is closest, the lowest ID among equals.
function closestInLength(matches, expected) {
  return matches.slice().sort(function (left, right) {
    return Math.abs(left.data.duration - expected.duration) - Math.abs(right.data.duration - expected.duration) || byID(left, right);
  })[0];
}

function severalVersionsError(found, expected, sameNameIDs) {
  var error = new BridgeError("There is more than one version of “" + expected.name + "”. Nothing was added.", SEVERAL_VERSIONS);
  error.versions = found.open.map(function (record) { return record.data; });
  error.ids = found.ids;
  error.known = found.ids.concat(sameNameIDs.filter(function (id) { return found.ids.indexOf(id) === -1; }));
  return error;
}

// The library row of a song added through Apple Music. Its album can be spelled
// differently there, so the length confirms it. Rows that were there before
// (`known`) are left out by the caller: another version can be just as long.
function isCatalogCopy(library, expected) {
  return sameTitleAndArtist(library, expected) && library.duration > 0 && expected.duration > 0 &&
    Math.abs(library.duration - expected.duration) <= 2;
}

function isLibraryCopyOf(library, expected) {
  if (!library) return false;
  if (expected.source === "catalog") return isCatalogCopy(library, expected);
  if (library.id === expected.id || sameRecordingMetadata(library, expected)) return true;
  return isDurationlessStream(expected) && sameTitleAndArtist(library, expected) &&
    (!expected.album || sameText(library.album, expected.album));
}

function chooseLibraryTrack(records, expected) {
  records = records.filter(function (record) { return record && record.data && cleanID(record.data.id); });
  var sameID = records.filter(function (record) { return cleanID(record.data.id) === expected.id; });
  if (sameID.length === 1) return sameID[0];
  if (sameID.length > 1) throw new BridgeError("Music returned multiple library tracks with the same ID.");
  if (expected.source === "catalog") return chooseAddedCopy(records, expected);
  if (isDurationlessStream(expected)) return settleVersions(matchesWithoutLength(records, expected), expected);
  // Music names the exact recording, so several copies of it are no reason to
  // stop: each of them is right.
  var copies = records.filter(function (record) { return sameRecordingMetadata(record.data, expected); });
  if (copies.length < 2) return copies[0] || null;
  var copy = closestInLength(copies, expected);
  return { handle: copy.handle, data: copy.data, ids: copies.map(function (record) { return record.data.id; }) };
}

// The row that Apple Music has just added, never one that was there before.
function chooseAddedCopy(records, expected) {
  var known = expected.known || [];
  function isKnown(record) { return known.indexOf(record.data.id) !== -1; }
  var added = records.filter(function (record) { return !isKnown(record) && isCatalogCopy(record.data, expected); });
  if (!added.length) return null;
  var copy = closestInLength(added, expected);
  var others = records.filter(function (record) { return isKnown(record) && sameTitleAndArtist(record.data, expected); });
  var result = { handle: copy.handle, data: copy.data,
    ids: added.concat(others).map(function (record) { return record.data.id; }) };
  if (others.length) result.version = copy.data.album;
  return result;
}

function requireRunning(adapter) {
  if (!adapter.isRunning()) {
    throw new BridgeError("Apple Music is not running.");
  }
}

function inspectPlaylist(adapter, playlist) {
  var info = adapter.playlistInfo(playlist);
  var id = cleanID(info && info.id);
  var name = boundedText(info && info.name, MAX_TEXT_LENGTH);
  if (!id || !name) throw new BridgeError("Music returned an incomplete playlist.");
  var className = boundedText(info.className, 80).toLowerCase().replace(/[ _-]/g, "");
  var specialKind = boundedText(info.specialKind, 80).toLowerCase().replace(/[ _-]/g, "");
  if (info.folder || className.indexOf("folderplaylist") !== -1 || specialKind === "folder") {
    throw new BridgeError("“" + name + "” is a folder, not a writable playlist.");
  }
  if (info.smart) throw new BridgeError("“" + name + "” is a Smart Playlist and cannot be used.");
  if (info.genius) throw new BridgeError("“" + name + "” is a Genius playlist and cannot be used.");
  return { handle: playlist, id: id, name: name };
}

function requireUnambiguous(matches, label) {
  if (matches.length > 1) {
    throw new BridgeError("More than one " + label + " playlist matched. No changes were made.");
  }
}

function resolveFavorites(adapter, favoritesID, favoritesName) {
  var id = cleanID(favoritesID);
  var matches;
  if (id) {
    matches = adapter.findPlaylistsByID(id);
    requireUnambiguous(matches, "stored favorites");
    if (matches.length === 1) return inspectPlaylist(adapter, matches[0]);
    // The saved ID is gone: a new Mac or a rebuilt library gives every
    // playlist a new ID. Find the playlist again by its exact name; the app
    // stores the ID this returns. Two playlists with that name still stop it
    // (16 November 2026).
  }
  matches = adapter.findPlaylistsByName(favoritesName);
  requireUnambiguous(matches, "named “" + favoritesName + "”");
  return matches.length === 1 ? inspectPlaylist(adapter, matches[0]) : null;
}

// The month's and the season's playlist are both found by their exact name.
function resolveMonth(adapter, monthName) {
  var matches = adapter.findPlaylistsByName(monthName);
  requireUnambiguous(matches, "named “" + monthName + "”");
  return matches.length === 1 ? inspectPlaylist(adapter, matches[0]) : null;
}

function createNamed(adapter, name) {
  var created = inspectPlaylist(adapter, adapter.createUserPlaylist(name));
  if (created.name !== name) throw new BridgeError("Music created a playlist with an unexpected name.");
  return created;
}

function currentTrackRecord(adapter) {
  var record = adapter.currentTrack();
  if (!record || !record.data) return null;
  var data = cleanTrackData(record.data);
  return data && data.id ? { handle: record.handle, data: data } : null;
}

function hasAny(adapter, playlist, ids) {
  return ids.some(function (id) { return adapter.playlistContains(playlist, { id: id }); });
}

// Every library ID that counts as this song.
function idsOf(record) { return record ? record.ids || [record.data.id] : []; }

function playlistSnapshot(adapter, resolved, missingID, missingName, ids) {
  if (!resolved) {
    return { id: cleanID(missingID) || null, name: missingName, exists: false, contains: false };
  }
  return {
    id: resolved.id,
    name: resolved.name,
    exists: true,
    contains: hasAny(adapter, resolved.handle, ids)
  };
}

// Where the episode is now. Podcasts reports a position together with the time
// it belonged to, sometimes minutes ago, so the time since then counts while it
// plays.
function episodePosition(playing, now) {
  var elapsed = Number(playing.elapsed);
  if (!isFinite(elapsed) || elapsed < 0) return null;
  var since = (now - Number(playing.timestamp)) / 1000;
  var rate = Number(playing.rate);
  if (playing.playing && isFinite(since) && since > 0 && rate > 0) elapsed += since * rate;
  return playing.duration > 0 ? Math.min(elapsed, playing.duration) : elapsed;
}

// The list entry at a position, or null: before the first song, at an entry
// that names no song, and when the list is silent for too long.
function songAt(songs, position) {
  var current = null;
  songs.forEach(function (song) {
    if (song && typeof song.start === "number" && song.start <= position &&
        (!current || song.start >= current.start)) current = song;
  });
  if (!current || !current.title || !current.artist) return null;
  return position - current.start <= LONGEST_SONG_SECONDS ? current : null;
}

// The song in the episode that Podcasts has loaded, when it has a song list. `note` says in a few
// words what was found, for TuneBar's log. Reading Podcasts uses a private
// macOS interface: whatever goes wrong here leaves TuneBar as it is without it.
function chartSong(adapter, folder) {
  try {
    var playing = adapter.podcastPlayback();
    if (!playing) return { note: "Now Playing cannot be read on this macOS" };
    if (playing.app !== PODCASTS_BUNDLE_ID || !CHART_EPISODE_PATTERN.test(playing.episode)) return {};
    var list = adapter.episodeSongs(folder, playing.episode);
    if (!list || !Array.isArray(list.songs) || !list.songs.length) return { note: playing.episode + ": no song list" };
    var position = episodePosition(playing, adapter.now());
    var song = position === null ? null : songAt(list.songs, position);
    if (!song) return { note: playing.episode + ": no song at this moment" };
    return {
      note: playing.episode + ": song found",
      playerState: playing.playing ? "playing" : "paused",
      track: cleanTrackData({
        id: "podcast:" + playing.episode + ":" + song.start,
        name: song.title, artist: song.artist, album: "", duration: 0,
        source: "podcasts", link: song.link
      })
    };
  } catch (error) {
    return { note: "Podcasts could not be read: " + boundedText(error && error.message, 200) };
  }
}

// Music comes first: Podcasts is looked at only while Music is not playing, and
// only when the app asked for it (`episodes` is the folder with the song lists).
function playback(request, adapter) {
  var running = adapter.isRunning();
  var current = running ? currentTrackRecord(adapter) : null;
  var result = {
    ok: true,
    running: running,
    playerState: running ? boundedText(adapter.playerState(), 40) || "unknown" : "stopped",
    track: current ? current.data : null
  };
  if (!request.episodes || (result.playerState !== "paused" && result.playerState !== "stopped")) return result;
  var episode = chartSong(adapter, String(request.episodes));
  if (episode.note) result.podcastNote = episode.note;
  if (episode.track) {
    result.playerState = episode.playerState;
    result.track = episode.track;
  }
  return result;
}

function snapshot(request, adapter) {
  var monthName = validateMonthName(request.monthName);
  var christmasName = validateChristmasName(request.christmasName);
  var favoritesName = favoritesNameOf(request);
  var result = playback(request, adapter);
  result.favorites = null;
  result.month = null;
  if (!result.running) return result;
  // Subscription and radio IDs belong to a different source; a radio station
  // even keeps one ID across songs. Membership is therefore checked only with
  // the library copy. No library copy means the song is in neither playlist.
  var found = result.track ? adapter.findLibraryTrack(result.track) : null;
  var ids = idsOf(found);
  if (result.track && result.track.source === "podcasts") {
    found = found || adapter.findInSavedPlaylists(result.track);
    result.reachable = Boolean(found);
  }
  // Saving it needs Apple Music's or the user's answer first.
  if (found && found.open) result.severalVersions = true;
  var favorites = resolveFavorites(adapter, request.favoritesID, favoritesName);
  var month = resolveMonth(adapter, monthName);
  result.favorites = playlistSnapshot(adapter, favorites, request.favoritesID, favoritesName, ids);
  result.month = playlistSnapshot(adapter, month, null, monthName, ids);
  if (christmasName) {
    result.christmas = playlistSnapshot(adapter, resolveMonth(adapter, christmasName), null, christmasName, ids);
  }
  return result;
}

// `key` is where the answer carries the playlist: "month" or "christmas".
function ensureNamed(adapter, name, key) {
  requireRunning(adapter);
  var existing = resolveMonth(adapter, name);
  var playlist = existing || createNamed(adapter, name);
  var result = { ok: true, created: !existing };
  result[key] = { id: playlist.id, name: playlist.name, exists: true };
  return result;
}

function ensureMonth(request, adapter) {
  return ensureNamed(adapter, validateMonthName(request.monthName), "month");
}

function ensureChristmas(request, adapter) {
  var name = validateChristmasName(request.christmasName);
  if (!name) throw new BridgeError("Invalid Christmas playlist name.");
  return ensureNamed(adapter, name, "christmas");
}

function validateTargets(value, christmasName) {
  if (!Array.isArray(value) || value.length === 0) {
    throw new BridgeError("Choose at least one playlist.");
  }
  var seen = {};
  return value.map(function (target) {
    if (target !== "favorites" && target !== "month" && !(target === "christmas" && christmasName)) {
      throw new BridgeError("Unknown playlist target.");
    }
    if (seen[target]) throw new BridgeError("A playlist target was repeated.");
    seen[target] = true;
    return target;
  });
}

function targetFailure(target, name, error) {
  var failure = { target: target, name: name, status: "failed", message: errorMessage(error) };
  var code = errorCode(error);
  if (code !== null) failure.code = code;
  return failure;
}

function addToOne(adapter, target, destination, source) {
  var name = destination.name;
  try {
    if (hasAny(adapter, destination.handle, idsOf(source))) {
      return { target: target, name: name, status: "alreadyPresent" };
    }
    var duplicated = adapter.duplicateTrack(source.handle, destination.handle);
    var returnedID = cleanID(duplicated && duplicated.id);
    var verificationTrack = {
      id: returnedID || source.data.id,
      name: source.data.name,
      artist: source.data.artist,
      album: source.data.album,
      duration: source.data.duration
    };
    var confirmed = adapter.playlistContains(destination.handle, verificationTrack);
    if (!confirmed && returnedID && returnedID !== source.data.id) {
      confirmed = adapter.playlistContains(destination.handle, source.data);
    }
    if (!confirmed) {
      return targetFailure(target, name, new BridgeError("Music did not confirm that the song was added."));
    }
    return { target: target, name: name, status: "added" };
  } catch (error) {
    return targetFailure(target, name, error);
  }
}

function add(request, adapter) {
  var monthName = validateMonthName(request.monthName);
  var christmasName = validateChristmasName(request.christmasName);
  var favoritesName = favoritesNameOf(request);
  var targets = validateTargets(request.targets, christmasName);
  var expected = validateExpectedTrack(request.track);
  // The version the user or Apple Music named, and the rows that were in the
  // library before the app had the song added.
  if (cleanID(request.versionID)) expected.versionID = cleanID(request.versionID);
  if (Array.isArray(request.known)) expected.known = request.known.map(cleanID);
  requireRunning(adapter);

  // The song to save is the one the user clicked, identified by its ID and
  // details. What Music plays by now does not matter: it may have moved on,
  // been skipped, paused or stopped (16 November 2026).
  var destinations = {};
  // The month and the season are created when a save is the first to need them.
  var names = { month: monthName, christmas: christmasName };
  var toCreate = [];

  // Resolve and validate every existing destination before the first write.
  targets.forEach(function (target) {
    if (target === "favorites") {
      var favorites = resolveFavorites(adapter, request.favoritesID, favoritesName);
      if (!favorites) {
        throw new BridgeError("No playlist named “" + favoritesName + "” exists. Create it in Music or choose another name in TuneBar’s Options. No changes were made.");
      }
      destinations.favorites = favorites;
    } else {
      var existing = resolveMonth(adapter, names[target]);
      if (existing) destinations[target] = existing;
      else toCreate.push(target);
    }
  });

  // Music rejects direct copies from its subscription source to user playlists.
  // Find or create the clicked song's library copy once, then use that concrete
  // library object (and its possibly different ID) for both destinations and
  // every retry.
  var librarySource;
  try {
    librarySource = adapter.prepareLibraryTrack(expected);
    if (!librarySource || !cleanID(librarySource.data.id) || !isLibraryCopyOf(librarySource.data, expected)) {
      throw new BridgeError("Music did not return a verified library copy. The song may be in your library; refresh before retrying.");
    }
  } catch (error) {
    var answer = { ok: true, track: expected, results: targets.map(function (target) {
      var name = target === "favorites" ? destinations.favorites.name : names[target];
      // Whichever version it is: one of them in the playlist is enough.
      if (error.versions && destinations[target] && hasAny(adapter, destinations[target].handle, error.ids)) {
        return { target: target, name: name, status: "alreadyPresent" };
      }
      return targetFailure(target, name, error);
    }) };
    if (error.versions) {
      answer.versions = error.versions;
      answer.known = error.known;
    }
    return answer;
  }

  var creationErrors = {};
  toCreate.forEach(function (target) {
    try {
      destinations[target] = createNamed(adapter, names[target]);
    } catch (error) {
      creationErrors[target] = error;
    }
  });

  var results = targets.map(function (target) {
    if (creationErrors[target]) return targetFailure(target, names[target], creationErrors[target]);
    // Playback may advance while Music imports. This is a captured library
    // reference, so both destinations still receive the song the user chose.
    return addToOne(adapter, target, destinations[target], librarySource);
  });
  var saved = { ok: true, results: results, track: expected, inLibrary: true };
  if (librarySource.version) saved.version = librarySource.version;
  return saved;
}

function executeOrThrow(request, adapter) {
  if (!request || typeof request !== "object" || Array.isArray(request)) {
    throw new BridgeError("Expected one JSON command object.");
  }
  if (request.command === "nowPlaying") return playback(request, adapter);
  if (request.command === "snapshot") return snapshot(request, adapter);
  if (request.command === "ensureMonth") return ensureMonth(request, adapter);
  if (request.command === "ensureChristmas") return ensureChristmas(request, adapter);
  if (request.command === "add") return add(request, adapter);
  throw new BridgeError("Unknown Music bridge command.");
}

function executeRequest(request, adapter) {
  try {
    return executeOrThrow(request, adapter);
  } catch (error) {
    return errorResult(error);
  }
}

function readProperty(object, key, fallback) {
  try {
    var property = object[key];
    var value = typeof property === "function" ? property() : property;
    return value === undefined || value === null ? fallback : value;
  } catch (_) {
    return fallback;
  }
}

function resolveQuery(query) {
  var value = typeof query === "function" ? query() : query;
  if (!value) return [];
  if (Array.isArray(value)) return value;
  try {
    return Array.prototype.slice.call(value);
  } catch (_) {
    return [value];
  }
}

// Reads what the Mac plays (read-only) and TuneBar's own song lists.
// MRNowPlayingRequest is a private class of macOS: it may disappear.
function makePodcastReader() {
  ObjC.import("Foundation");

  return {
    playback: function () {
      $.NSBundle.bundleWithPath("/System/Library/PrivateFrameworks/MediaRemote.framework/").load;
      var Request = $.NSClassFromString("MRNowPlayingRequest");
      if (!Request || !Request.localNowPlayingPlayerPath) return null;
      var app = ObjC.unwrap(Request.localNowPlayingPlayerPath.client.bundleIdentifier);
      if (app !== PODCASTS_BUNDLE_ID) return { app: app };
      var info = Request.localNowPlayingItem.nowPlayingInfo;
      function value(key) { return ObjC.unwrap(info.objectForKey("kMRMediaRemoteNowPlayingInfo" + key)); }
      return {
        app: app,
        playing: Boolean(Request.localIsPlaying),
        episode: String(value("ExternalContentIdentifier")),
        elapsed: value("ElapsedTime"),
        timestamp: Number(value("Timestamp")),
        rate: value("PlaybackRate"),
        duration: value("Duration")
      };
    },
    // `episode` has passed CHART_EPISODE_PATTERN, so it cannot leave the folder.
    songs: function (folder, episode) {
      var text = $.NSString.stringWithContentsOfFileEncodingError(
        folder + "/" + episode + ".json", $.NSUTF8StringEncoding, null);
      var json = ObjC.unwrap(text);
      return json ? JSON.parse(json) : null;
    }
  };
}

function makeJXAAdapter(music, podcasts) {
  var cachedLibraryContext = null;
  var libraryCandidateCache = {};

  function find(filter) {
    return resolveQuery(music.userPlaylists.whose(filter));
  }

  function currentPlaylistID() {
    try {
      return cleanID(readProperty(readProperty(music, "currentPlaylist", null), "persistentID", ""));
    } catch (_) {
      return "";
    }
  }

  function trackData(track) {
    return {
      id: readProperty(track, "persistentID", ""),
      name: readProperty(track, "name", ""),
      artist: readProperty(track, "artist", ""),
      album: readProperty(track, "album", ""),
      duration: readProperty(track, "duration", 0)
    };
  }

  function libraryPlaylist() {
    if (cachedLibraryContext) return cachedLibraryContext;
    // JXA's whose() does not reliably coerce source-kind enum strings.
    var sources = resolveQuery(music.sources).filter(function (source) {
      return String(source.kind()) === "library";
    });
    if (sources.length !== 1) throw new BridgeError("Music did not expose one main library source.");
    var playlists = resolveQuery(sources[0].libraryPlaylists);
    if (playlists.length !== 1) throw new BridgeError("Music did not expose one main library playlist.");
    cachedLibraryContext = { source: sources[0], playlist: playlists[0] };
    return cachedLibraryContext;
  }

  function record(track) { return { handle: track, data: cleanTrackData(trackData(track)) }; }

  function libraryCandidates(property, value, fresh) {
    var key = property + "\u0000" + value;
    if (!fresh && Object.prototype.hasOwnProperty.call(libraryCandidateCache, key)) {
      return libraryCandidateCache[key];
    }
    var library = libraryPlaylist().playlist;
    var filter = {};
    filter[property] = value;
    var candidates = resolveQuery(library.tracks.whose(filter));
    if (!fresh) libraryCandidateCache[key] = candidates;
    return candidates;
  }

  function findLibraryTrack(expected, fresh) {
    // An episode's song has no Music ID, only a title and an artist. The
    // catalogue's ID is not Music's ID either.
    var byID = expected.source ? [] : libraryCandidates("persistentID", expected.id, Boolean(fresh));
    if (byID.length) return chooseLibraryTrack(byID.map(record), expected);
    if (!expected.name || !expected.artist) return null;
    if (!isDurationlessStream(expected) && (!expected.album || expected.duration <= 0)) return null;
    // Music rejects compound JXA predicates on some versions. Query the title
    // in Music, then compare all metadata on that small candidate set locally.
    var candidates = inEitherSpelling(expected.name, function (name) {
      return libraryCandidates("name", name, Boolean(fresh));
    });
    return chooseLibraryTrack(candidates.map(record), expected);
  }

  // A title can be stored with the other form of an accented letter.
  function inEitherSpelling(name, search) {
    var found = search(name);
    var forms = [name.normalize("NFC"), name.normalize("NFD")];
    for (var index = 0; index < forms.length && !found.length; index += 1) {
      if (forms[index] !== name) found = search(forms[index]);
    }
    return found;
  }

  // An episode's song that is not in the library is often in an Apple Music
  // playlist saved there ("Top 100: Global"). Music can add it from there
  // without playing it. The same recording usually sits in several playlists;
  // recordings on different albums are versions, as in the library.
  function findInSavedPlaylists(expected) {
    var rows = inEitherSpelling(expected.name, function (name) {
      var perPlaylist = [];
      try {
        perPlaylist = resolveQuery(libraryPlaylist().source.subscriptionPlaylists.tracks.whose({ name: name }));
      } catch (error) {
        // "No such object": no saved playlist has this title.
        if (errorCode(error) !== -1728 && errorCode(error) !== -1719) throw error;
      }
      return [].concat.apply([], perPlaylist);
    }).map(record).filter(function (item) {
      return item.data.id && item.data.duration > 0 && sameTitleAndArtist(item.data, expected);
    });
    var found = settleVersions(rows, expected);
    // These are not library IDs: no playlist of his can have them.
    if (found) found.ids = [];
    return found;
  }

  function libraryIDsNamed(name) {
    var ids = {};
    libraryCandidates("name", name, true).forEach(function (track) {
      var id = cleanID(readProperty(track, "persistentID", ""));
      if (id) ids[id] = true;
    });
    return ids;
  }

  // Errors after which a second "add to library" attempt could act on a
  // request Music may still be working on, or cannot succeed at all.
  var NO_IMPORT_FALLBACK = { "-1712": true, "-1743": true, "-600": true, "-609": true };

  // Ask Music to add a track to the library. Which destination Music accepts
  // depends on the kind of track, and the wrong one answers "Message not
  // understood" (-1708):
  //  - a catalogue stream or a radio song (URL track): the library source;
  //  - a song of an Apple Music playlist saved in the library (shared track,
  //    for example "New Music"): the library playlist (16 November 2026).
  // Try the source, then the library playlist. Music can acknowledge before
  // the library row exists, so callers still poll for the copy.
  function importIntoLibrary(handle) {
    var library = libraryPlaylist();
    var destinations = [library.source, library.playlist];
    var firstError = null;
    for (var index = 0; index < destinations.length; index += 1) {
      try {
        music.duplicate(handle, { to: destinations[index] });
        return;
      } catch (error) {
        if (NO_IMPORT_FALLBACK[String(errorCode(error))]) throw error;
        if (!firstError) firstError = error;
      }
    }
    throw new BridgeError("Music refused to add this song to your library (" +
      boundedText(firstError && firstError.message, 120) + "). Nothing was added to your playlists. " +
      "Add it in Music (… › Add to Library), then save again.", errorCode(firstError));
  }

  // The playing track, when it is still the clicked song.
  function playingTrack(expected) {
    var track;
    try { track = music.currentTrack(); } catch (_) { return null; }
    return sameTrack(cleanTrackData(trackData(track)), expected) ? track : null;
  }

  function playingMatches(expected) { return Boolean(playingTrack(expected)); }

  // A clicked song that Music has moved on from: find it by its ID in the
  // playlist it was playing from, or in the playlist that plays now (a skip
  // normally stays in the same playlist). Title and artist must match too.
  function findInPlaylists(expected) {
    var playlistIDs = [];
    if (expected.playlistID) playlistIDs.push(expected.playlistID);
    var nowPlaying = currentPlaylistID();
    if (nowPlaying && playlistIDs.indexOf(nowPlaying) === -1) playlistIDs.push(nowPlaying);
    for (var index = 0; index < playlistIDs.length; index += 1) {
      var tracks = [];
      try {
        resolveQuery(music.playlists.whose({ persistentID: playlistIDs[index] })).forEach(function (playlist) {
          tracks = tracks.concat(resolveQuery(playlist.tracks.whose({ persistentID: expected.id })));
        });
      } catch (_) {
        continue;
      }
      for (var position = 0; position < tracks.length; position += 1) {
        if (sameTitleAndArtist(cleanTrackData(trackData(tracks[position])), expected)) return tracks[position];
      }
    }
    return null;
  }

  // A radio song is a URL track: its handle stands for the station, so it
  // imports whatever song the station plays at that moment. Confirm the song
  // right before and right after the import command, and accept only a
  // library row that did not exist before, with the same title, artist and
  // album (15 November 2026).
  function importRadioTrack(expected) {
    var before = libraryIDsNamed(expected.name);
    var station = playingTrack(expected);
    if (!station) {
      throw new BridgeError("“" + expected.name + "” was on the radio and has ended, and it is not in your library. " +
        "Music can add a radio song only while it plays. Nothing was added.");
    }
    importIntoLibrary(station);
    // The station may move on in the very moment of the import. The check
    // that matters is the result: only a new library row with the clicked
    // song's title, artist and album is accepted. When the station moved on,
    // the row either appears soon or Music took the next song instead.
    var movedOn = !playingMatches(expected);
    libraryCandidateCache = {};
    var deadline = Date.now() + (movedOn ? 15000 : 90000);
    do {
      var fresh = libraryCandidates("name", expected.name, true).map(record).filter(function (item) {
        return item.data && item.data.id && !before[item.data.id];
      });
      var imported = chooseLibraryTrack(fresh, expected);
      if (imported && !imported.open) return imported;
      delay(0.5);
    } while (Date.now() < deadline);
    if (movedOn) {
      throw new BridgeError("The radio moved on in the moment Music was adding “" + expected.name +
        "” to your library, and Music did not add it. Nothing was added to your playlists.");
    }
    throw new BridgeError("Music has not made this radio song available in your library yet. Nothing was added to your playlists. Try again in a moment; TuneBar will check for the library copy first.");
  }

  // `expected` is the song the user clicked. Its library copy is looked up
  // first, so a song that is in the library is saved whatever Music plays now.
  // Only a song that still has to be added to the library needs a live track:
  // the playing one, or the same ID in its playlist.
  function prepareLibraryTrack(expected) {
    var source = { data: expected };
    var existing = findLibraryTrack(expected);
    if (existing && existing.open) throw severalVersionsError(existing, expected, Object.keys(libraryIDsNamed(expected.name)));
    if (existing) return existing;
    if (expected.source === "podcasts") {
      // Music can import what it plays or what a saved playlist has. TuneBar
      // never starts playback, so the app adds any other song through Apple
      // Music and asks again with source "catalog".
      source = findInSavedPlaylists(expected);
      if (!source) {
        throw new BridgeError("“" + expected.name + "” is not in your library. Nothing was added.", NOT_IN_LIBRARY);
      }
      if (source.open) throw severalVersionsError(source, expected, Object.keys(libraryIDsNamed(expected.name)));
    } else if (expected.source === "catalog") {
      if (isDurationlessStream(expected)) throw new BridgeError("Apple Music gave no length for this song, so its library copy cannot be confirmed. Nothing was added to your playlists.");
    } else if (isDurationlessStream(expected)) {
      return importRadioTrack(expected);
    } else {
      if (!expected.artist || !expected.album || expected.duration <= 0) {
        throw new BridgeError("This stream lacks the details needed to verify its library copy. No playlist changes were made.");
      }
      source.handle = playingTrack(expected) || findInPlaylists(expected);
      if (!source.handle) {
        throw new BridgeError("“" + expected.name + "” is not in your library, and Music no longer has it at hand to add it. " +
          "Play it again, then save. Nothing was added.");
      }
    }
    if (expected.source !== "catalog") importIntoLibrary(source.handle);
    // The import changes the library collection. Discard every cached candidate
    // and force fresh queries while polling so a previous miss cannot hide it.
    libraryCandidateCache = {};
    // Music may acknowledge the import well before its library row is visible.
    // Keep the same save operation alive through that delay; never re-import
    // inside the poll loop or require a second click after only 15 seconds.
    var deadline = Date.now() + 90000;
    do {
      var imported = findLibraryTrack(source.data, true);
      if (imported && source.version) imported.version = source.version;
      if (imported) return imported;
      delay(0.5);
    } while (Date.now() < deadline);
    if (expected.source === "catalog") {
      throw new BridgeError("Apple Music accepted “" + expected.name + "”, but it has not appeared in your library on this Mac yet. Nothing was added to your playlists. Save it again in a moment.", NOT_ARRIVED);
    }
    throw new BridgeError("Music has not made this song available in the library yet. Nothing was added to your playlists. Try again in a moment; TuneBar will check for the existing library copy first.");
  }

  return {
    isRunning: function () {
      return Boolean(music.running());
    },
    playerState: function () {
      return String(music.playerState());
    },
    currentTrack: function () {
      var track;
      try {
        track = music.currentTrack();
      } catch (_) {
        return null;
      }
      var data = trackData(track);
      if (!cleanID(data.id)) return null;
      data.playlistID = currentPlaylistID();
      return { handle: track, data: data };
    },
    now: function () { return Date.now(); },
    podcastPlayback: function () { return podcasts.playback(); },
    episodeSongs: function (folder, episode) { return podcasts.songs(folder, episode); },
    findLibraryTrack: findLibraryTrack,
    findInSavedPlaylists: findInSavedPlaylists,
    prepareLibraryTrack: prepareLibraryTrack,
    findPlaylistsByName: function (name) {
      return find({ name: name });
    },
    findPlaylistsByID: function (id) {
      return find({ persistentID: id });
    },
    playlistInfo: function (playlist) {
      var className = readProperty(playlist, "class", "");
      var specialKind = readProperty(playlist, "specialKind", "");
      return {
        id: readProperty(playlist, "persistentID", ""),
        name: readProperty(playlist, "name", ""),
        smart: Boolean(readProperty(playlist, "smart", false)),
        genius: Boolean(readProperty(playlist, "genius", false)),
        folder: String(className).toLowerCase().indexOf("folder") !== -1 || String(specialKind).toLowerCase() === "folder",
        className: String(className),
        specialKind: String(specialKind)
      };
    },
    playlistContains: function (playlist, track) {
      var id = cleanID(track && track.id);
      if (!id) return false;
      // Callers supply the library ID, never the transient subscription ID.
      return resolveQuery(playlist.tracks.whose({ persistentID: id })).length > 0;
    },
    // Music 1.7.2 (macOS 27.2.1) answers "Can't convert types" (-1700) to
    // JXA's `userPlaylists.push(UserPlaylist(...))`, so no month playlist
    // could be created from 1 December 2026 on. Music's own `make` command
    // works there; push stays as the fallback for a Music that does not
    // understand `make`. Only a refusal is retried: after a timeout or a quit
    // Music may have made the playlist, and a second attempt would add a
    // second one.
    createUserPlaylist: function (name) {
      try {
        return music.make({ new: "userPlaylist", withProperties: { name: name } });
      } catch (error) {
        if (NO_IMPORT_FALLBACK[String(errorCode(error))]) throw error;
        var playlist = music.UserPlaylist({ name: name });
        music.userPlaylists.push(playlist);
        return playlist;
      }
    },
    duplicateTrack: function (track, playlist) {
      var duplicated = music.duplicate(track, { to: playlist });
      var resolved = resolveQuery(duplicated);
      var item = resolved.length ? resolved[0] : duplicated;
      return { id: readProperty(item, "persistentID", "") };
    }
  };
}

function run(argv) {
  try {
    if (!argv || argv.length !== 1) throw new BridgeError("Expected exactly one JSON argument.");
    var request = JSON.parse(argv[0]);
    // Constructing an Application proxy does not launch Music. No property other
    // than running() is read until the core has confirmed it is already open.
    var music = Application(MUSIC_BUNDLE_ID);
    return JSON.stringify(executeRequest(request, makeJXAAdapter(music, makePodcastReader())));
  } catch (error) {
    return JSON.stringify(errorResult(error));
  }
}

if (typeof module !== "undefined" && module.exports) {
  module.exports = {
    DEFAULT_FAVORITES_NAME: DEFAULT_FAVORITES_NAME,
    MONTH_NAME_PATTERN: MONTH_NAME_PATTERN,
    cleanTrackData: cleanTrackData,
    sameTrack: sameTrack,
    sameText: sameText,
    episodePosition: episodePosition,
    songAt: songAt,
    chooseLibraryTrack: chooseLibraryTrack,
    executeRequest: executeRequest,
    makeJXAAdapter: makeJXAAdapter
  };
}
