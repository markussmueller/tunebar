"use strict";

const test = require("node:test");
const assert = require("node:assert/strict");
const path = require("node:path");

const {
  chooseLibraryTrack,
  episodePosition,
  executeRequest,
  makeJXAAdapter,
  songAt
} = require(path.join(__dirname, "../Resources/MusicBridge.js"));

const STREAM_SONG = Object.freeze({
  id: "STREAM-ABC123",
  name: "Test Song",
  artist: "Test Artist",
  album: "Test Album",
  duration: 201.25
});
const LIBRARY_SONG = Object.freeze({ ...STREAM_SONG, id: "LIBRARY-DEF456" });

function trackRecord(data, handle = { track: data.id }) {
  return { handle, data: { ...data } };
}

function playlist(id, name, options = {}) {
  return {
    id,
    name,
    smart: Boolean(options.smart),
    genius: Boolean(options.genius),
    folder: Boolean(options.folder),
    className: options.folder ? "folderPlaylist" : "userPlaylist",
    specialKind: options.folder ? "folder" : "none",
    tracks: new Set(options.tracks || [])
  };
}

function mockAdapter(options = {}) {
  const playlists = [...(options.playlists || [])];
  const calls = {
    create: [], duplicate: [], byName: [], byID: [], contains: [],
    findLibrary: [], prepare: [], currentTrack: 0, order: []
  };
  const currentSequence = options.currentSequence ? [...options.currentSequence] : null;
  const playbackHandle = options.playbackHandle || { playbackSource: true };
  const defaultLibrary = trackRecord(
    options.libraryData || STREAM_SONG,
    options.libraryHandle || { librarySource: true }
  );
  let currentIndex = 0;

  function selectedLibraryRecord() {
    return Object.prototype.hasOwnProperty.call(options, "libraryTrack")
      ? options.libraryTrack
      : defaultLibrary;
  }

  const adapter = {
    calls,
    playlists,
    now: () => options.now || 0,
    podcastPlayback: () => {
      calls.podcasts = (calls.podcasts || 0) + 1;
      if (typeof options.podcast === "function") return options.podcast();
      return options.podcast === undefined ? { app: "com.apple.Music" } : options.podcast;
    },
    episodeSongs: (folder, episode) => (options.episodes || {})[`${folder}/${episode}`] || null,
    findInSavedPlaylists: () => options.savedPlaylistTrack || null,
    isRunning: () => options.running !== false,
    playerState: () => options.playerState || "playing",
    currentTrack: () => {
      calls.currentTrack += 1;
      const data = currentSequence
        ? currentSequence[Math.min(currentIndex++, currentSequence.length - 1)]
        : (options.currentTrack === undefined ? STREAM_SONG : options.currentTrack);
      return data ? { handle: playbackHandle, data: { ...data } } : null;
    },
    findLibraryTrack: (expected) => {
      calls.findLibrary.push({ ...expected });
      if (typeof options.findLibraryTrack === "function") return options.findLibraryTrack(expected);
      return selectedLibraryRecord();
    },
    prepareLibraryTrack: (source) => {
      calls.prepare.push(source);
      calls.order.push("prepare");
      if (options.prepareError) throw options.prepareError;
      if (typeof options.prepareLibraryTrack === "function") return options.prepareLibraryTrack(source);
      return selectedLibraryRecord();
    },
    findPlaylistsByName: (name) => {
      calls.byName.push(name);
      return playlists.filter((item) => item.name === name);
    },
    findPlaylistsByID: (id) => {
      calls.byID.push(id);
      return playlists.filter((item) => item.id === id);
    },
    playlistInfo: (item) => ({ ...item }),
    playlistContains: (item, track) => {
      calls.contains.push({ playlist: item, track: { ...track } });
      return item.tracks.has(track.id);
    },
    createUserPlaylist: (name) => {
      calls.create.push(name);
      calls.order.push("create");
      if (options.createError) throw options.createError;
      const made = playlist(options.createdID || `NEW-${calls.create.length}`, name);
      playlists.push(made);
      return made;
    },
    duplicateTrack: (source, destination) => {
      calls.duplicate.push({ source, destination });
      calls.order.push(`duplicate:${destination.id}`);
      const failure = options.duplicateErrors && options.duplicateErrors[destination.id];
      if (failure) throw failure;
      const prepared = selectedLibraryRecord();
      const returnedID = options.returnedIDs && options.returnedIDs[destination.id];
      const id = returnedID || (prepared && prepared.data.id);
      if (id) destination.tracks.add(id);
      return { id: id || "" };
    }
  };
  return adapter;
}

function addRequest(overrides = {}) {
  return {
    command: "add",
    monthName: "October 2026",
    track: { ...STREAM_SONG },
    targets: ["favorites", "month"],
    ...overrides
  };
}

function jxaTrack(data, tag = data.id) {
  return {
    tag,
    persistentID: () => data.id,
    name: () => data.name,
    artist: () => data.artist,
    album: () => data.album,
    duration: () => data.duration
  };
}

function appleEventError(message, errorNumber) {
  const error = new Error(message);
  error.errorNumber = errorNumber;
  return error;
}

// `refuse(destination)` may return an Error for one destination of Music's
// duplicate command, as Music does for the wrong kind of destination.
function fakeLibraryMusic({ initialTracks = [], importedTrack = null, playing = null, refuse = null,
  playlists = [], currentPlaylistID = "" } = {}) {
  let importedVisible = false;
  let importStarted = false;
  const calls = {
    duplicate: [], metadataQueries: 0, idQueries: 0, delays: 0,
    sourceReads: 0, sourceKindReads: 0, libraryPlaylistReads: 0
  };
  const source = {
    kind() {
      calls.sourceKindReads += 1;
      return "library";
    }
  };
  const libraryPlaylist = {
    kind: "library-playlist",
    tracks: {
      whose(filter) {
        const tracks = initialTracks.concat(importedVisible && importedTrack ? [importedTrack] : []);
        if (filter.persistentID) {
          calls.idQueries += 1;
          return tracks.filter((item) => item.persistentID() === filter.persistentID);
        }
        calls.metadataQueries += 1;
        return tracks.filter((item) => item.name() === filter.name);
      }
    }
  };
  Object.defineProperty(source, "libraryPlaylists", {
    get() {
      calls.libraryPlaylistReads += 1;
      return [libraryPlaylist];
    }
  });
  const music = {
    currentTrack() {
      const data = typeof playing === "function" ? playing(calls) : playing;
      if (!data) throw new Error("No current track.");
      return jxaTrack(data, "current");
    },
    currentPlaylist() {
      if (!currentPlaylistID) throw new Error("No current playlist.");
      return { persistentID: () => currentPlaylistID };
    },
    // [{ id, tracks: [jxaTrack] }], as music.playlists.whose({ persistentID })
    playlists: {
      whose(filter) {
        calls.playlistQueries = (calls.playlistQueries || 0) + 1;
        return playlists.filter((item) => item.id === filter.persistentID).map((item) => ({
          tracks: { whose: (inner) => item.tracks.filter((track) => track.persistentID() === inner.persistentID) }
        }));
      }
    },
    duplicate(track, options) {
      calls.duplicate.push({ track, destination: options.to });
      const refusal = refuse && refuse(options.to);
      if (refusal) throw refusal;
      importStarted = true;
      return true;
    }
  };
  Object.defineProperty(music, "sources", {
    get() {
      calls.sourceReads += 1;
      return [source];
    }
  });
  return {
    music,
    calls,
    source,
    libraryPlaylist,
    revealImportedTrack() {
      calls.delays += 1;
      if (importStarted) importedVisible = true;
    }
  };
}

test("nowPlaying returns only live playback data without library or playlist work", () => {
  const adapter = mockAdapter({ playlists: [playlist("A", "Favorites")], libraryData: LIBRARY_SONG });
  const result = executeRequest({ command: "nowPlaying" }, adapter);

  assert.deepEqual(result, {
    ok: true,
    running: true,
    playerState: "playing",
    track: { ...STREAM_SONG }
  });
  assert.equal(adapter.calls.currentTrack, 1);
  assert.deepEqual(adapter.calls.findLibrary, []);
  assert.deepEqual(adapter.calls.byName, []);
  assert.deepEqual(adapter.calls.byID, []);
  assert.deepEqual(adapter.calls.contains, []);
  assert.deepEqual(adapter.calls.prepare, []);
  assert.deepEqual(adapter.calls.create, []);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("nowPlaying does not read the track or library when Music is closed", () => {
  const adapter = mockAdapter({ running: false });
  const result = executeRequest({ command: "nowPlaying" }, adapter);

  assert.deepEqual(result, {
    ok: true,
    running: false,
    playerState: "stopped",
    track: null
  });
  assert.equal(adapter.calls.currentTrack, 0);
  assert.deepEqual(adapter.calls.findLibrary, []);
  assert.deepEqual(adapter.calls.byName, []);
});

test("nowPlaying safely bounds playback read errors without broader lookups", () => {
  const adapter = mockAdapter();
  adapter.currentTrack = () => { throw new Error("Playback read denied " + "x".repeat(1000)); };
  const result = executeRequest({ command: "nowPlaying" }, adapter);

  assert.equal(result.ok, false);
  assert.match(result.error, /^Playback read denied/);
  assert.ok(result.error.length <= 700);
  assert.deepEqual(adapter.calls.findLibrary, []);
  assert.deepEqual(adapter.calls.byName, []);
  assert.deepEqual(adapter.calls.contains, []);
});

test("deduplicates the prepared library ID before writing", () => {
  const favorites = playlist("AWESOME", "Favorites", { tracks: [LIBRARY_SONG.id] });
  const adapter = mockAdapter({ playlists: [favorites], libraryData: LIBRARY_SONG });
  const result = executeRequest(addRequest({ targets: ["favorites"] }), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(result.results, [{ target: "favorites", name: "Favorites", status: "alreadyPresent" }]);
  assert.equal(adapter.calls.prepare.length, 1);
  assert.equal(adapter.calls.duplicate.length, 0);
  assert.equal(adapter.calls.contains[0].track.id, LIBRARY_SONG.id);
});

test("rejects an ambiguous existing target before library preparation or writes", () => {
  const adapter = mockAdapter({
    playlists: [playlist("A1", "Favorites"), playlist("A2", "Favorites")],
    libraryData: LIBRARY_SONG
  });
  const result = executeRequest(addRequest(), adapter);

  assert.equal(result.ok, false);
  assert.match(result.error, /More than one/);
  assert.deepEqual(adapter.calls.prepare, []);
  assert.deepEqual(adapter.calls.create, []);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("the clicked song is saved after Music has moved on to another song", () => {
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "October 2026");
  const adapter = mockAdapter({
    playlists: [favorites, month],
    currentTrack: { ...STREAM_SONG, id: "DIFFERENT", name: "The next song" },
    libraryData: LIBRARY_SONG
  });
  const result = executeRequest(addRequest(), adapter);

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(result.track.name, STREAM_SONG.name);
  // The save never asks Music what plays; it asks for the clicked song.
  assert.equal(adapter.calls.currentTrack, 0);
  assert.equal(adapter.calls.prepare[0].id, STREAM_SONG.id);
  assert.deepEqual([...favorites.tracks], [LIBRARY_SONG.id]);
  assert.deepEqual([...month.tracks], [LIBRARY_SONG.id]);
});

test("the clicked song is saved when Music has stopped and has no current song", () => {
  const month = playlist("M", "October 2026");
  const adapter = mockAdapter({ playlists: [month], currentTrack: null, libraryData: LIBRARY_SONG });
  const result = executeRequest(addRequest({ targets: ["month"] }), adapter);

  assert.deepEqual(result.results.map((item) => item.status), ["added"]);
  assert.deepEqual([...month.tracks], [LIBRARY_SONG.id]);
});

test("uses one prepared library source with a different ID for both targets", () => {
  const playbackHandle = { subscriptionSpecifier: true };
  const libraryHandle = { fixedLibrarySpecifier: true };
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "October 2026");
  const adapter = mockAdapter({
    playlists: [favorites, month], playbackHandle, libraryHandle,
    libraryData: LIBRARY_SONG
  });
  const result = executeRequest(addRequest(), adapter);

  assert.equal(result.ok, true);
  assert.equal(result.track.id, STREAM_SONG.id);
  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(adapter.calls.prepare[0].id, STREAM_SONG.id);
  assert.equal(adapter.calls.duplicate[0].source, libraryHandle);
  assert.equal(adapter.calls.duplicate[1].source, libraryHandle);
  assert.equal(favorites.tracks.has(LIBRARY_SONG.id), true);
  assert.equal(month.tracks.has(LIBRARY_SONG.id), true);
  assert.equal(favorites.tracks.has(STREAM_SONG.id), false);
});

test("preserves partial duplicate success with the same library source", () => {
  const libraryHandle = { fixedLibrarySpecifier: true };
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "October 2026");
  const adapter = mockAdapter({
    playlists: [favorites, month], libraryHandle, libraryData: LIBRARY_SONG,
    duplicateErrors: { M: new Error("Music refused the second duplicate") }
  });
  const result = executeRequest(addRequest(), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(result.results.map((item) => item.status), ["added", "failed"]);
  assert.match(result.results[1].message, /refused/);
  assert.equal(adapter.calls.duplicate[0].source, libraryHandle);
  assert.equal(adapter.calls.duplicate[1].source, libraryHandle);
});

test("preparation failure produces target failures and no playlist writes", () => {
  const favorites = playlist("A", "Favorites");
  const adapter = mockAdapter({
    playlists: [favorites],
    prepareError: new Error("Music is still importing the subscription song")
  });
  const result = executeRequest(addRequest(), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(result.results.map((item) => item.status), ["failed", "failed"]);
  assert.match(result.results[0].message, /still importing/);
  assert.match(result.results[1].message, /still importing/);
  assert.deepEqual(adapter.calls.create, []);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("idempotent retry reuses the library ID while the stream keeps playing", () => {
  const favorites = playlist("A", "Favorites");
  const adapter = mockAdapter({ playlists: [favorites], libraryData: LIBRARY_SONG });

  const first = executeRequest(addRequest({ targets: ["favorites"] }), adapter);
  const retry = executeRequest(addRequest({ targets: ["favorites"] }), adapter);

  assert.equal(first.results[0].status, "added");
  assert.equal(retry.results[0].status, "alreadyPresent");
  assert.equal(adapter.calls.prepare.length, 2);
  assert.equal(adapter.calls.duplicate.length, 1);
  assert.equal(adapter.calls.currentTrack, 0);
  assert.equal(favorites.tracks.has(LIBRARY_SONG.id), true);
});

test("playback may advance after preparation without changing either destination", () => {
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "October 2026");
  const nextSong = { ...STREAM_SONG, id: "NEXT-STREAM", name: "Next Song" };
  const adapter = mockAdapter({
    playlists: [favorites, month],
    currentSequence: [STREAM_SONG, STREAM_SONG, nextSong],
    libraryData: LIBRARY_SONG
  });
  const result = executeRequest(addRequest(), adapter);

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(adapter.calls.currentTrack, 0);
  assert.equal(adapter.calls.duplicate.length, 2);
  assert.equal(favorites.tracks.has(LIBRARY_SONG.id), true);
  assert.equal(month.tracks.has(LIBRARY_SONG.id), true);
});

test("snapshot displays the stream ID but checks membership with the library ID", () => {
  const favorites = playlist("A", "Favorites", { tracks: [LIBRARY_SONG.id] });
  const month = playlist("M", "October 2026", { tracks: [LIBRARY_SONG.id] });
  const adapter = mockAdapter({ playlists: [favorites, month], libraryData: LIBRARY_SONG });
  const result = executeRequest({ command: "snapshot", monthName: "October 2026" }, adapter);

  assert.equal(result.ok, true);
  assert.equal(result.track.id, STREAM_SONG.id);
  assert.equal(result.favorites.contains, true);
  assert.equal(result.month.contains, true);
  assert.deepEqual(adapter.calls.contains.map((call) => call.track.id), [LIBRARY_SONG.id, LIBRARY_SONG.id]);
});

test("several library copies of the recording Music plays: the closest one is taken, always the same, and any copy in a playlist counts", () => {
  const one = trackRecord({ ...LIBRARY_SONG, id: "LIB-ONE" }), two = trackRecord({ ...LIBRARY_SONG, id: "LIB-TWO" });
  const off = trackRecord({ ...LIBRARY_SONG, id: "LIB-AAA", duration: LIBRARY_SONG.duration + 0.4 });
  for (const order of [[one, two, off], [off, two, one]]) {
    const chosen = chooseLibraryTrack(order, STREAM_SONG);
    assert.equal(chosen.data.id, "LIB-ONE");
    assert.deepEqual([...chosen.ids].sort(), ["LIB-AAA", "LIB-ONE", "LIB-TWO"]);
    assert.equal("open" in chosen, false);
  }
  assert.equal(chooseLibraryTrack([one, two], { ...STREAM_SONG, id: "LIB-TWO" }).data.id, "LIB-TWO", "the playing library track itself decides");

  const favorites = playlist("A", "Favorites", { tracks: ["LIB-TWO"] }), month = playlist("M", "October 2026");
  const adapter = mockAdapter({ playlists: [favorites, month], libraryTrack: chooseLibraryTrack([one, two], STREAM_SONG) });
  assert.equal(executeRequest({ command: "snapshot", monthName: "October 2026" }, adapter).favorites.contains, true);
  const result = executeRequest(addRequest(), adapter);
  assert.deepEqual(result.results.map((item) => item.status), ["alreadyPresent", "added"]);
  assert.deepEqual([...favorites.tracks], ["LIB-TWO"], "no second copy");
});

test("JXA preparation reuses an existing metadata match without importing", () => {
  const existing = jxaTrack(LIBRARY_SONG, "existing-library-track");
  const sameTitleWrongRecording = jxaTrack({
    ...LIBRARY_SONG,
    id: "LIBRARY-DISTRACTOR",
    artist: "Different Artist",
    album: "Different Album",
    duration: 333
  }, "same-title-distractor");
  const fake = fakeLibraryMusic({ initialTracks: [sameTitleWrongRecording, existing] });
  const adapter = makeJXAAdapter(fake.music);
  const result = adapter.prepareLibraryTrack(STREAM_SONG);

  assert.equal(result.handle, existing);
  assert.equal(result.data.id, LIBRARY_SONG.id);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("JXA adapter reuses stable library context and read candidates per execution", () => {
  const existing = jxaTrack(LIBRARY_SONG, "cached-library-track");
  const fake = fakeLibraryMusic({ initialTracks: [existing] });
  const adapter = makeJXAAdapter(fake.music);

  const first = adapter.findLibraryTrack(STREAM_SONG);
  const second = adapter.findLibraryTrack(STREAM_SONG);

  assert.equal(first.handle, existing);
  assert.equal(second.handle, existing);
  assert.equal(fake.calls.sourceReads, 1);
  assert.equal(fake.calls.sourceKindReads, 1);
  assert.equal(fake.calls.libraryPlaylistReads, 1);
  assert.equal(fake.calls.idQueries, 1);
  assert.equal(fake.calls.metadataQueries, 1);
});

test("JXA preparation duplicates to the library source and polls after a true result", () => {
  const imported = jxaTrack(LIBRARY_SONG, "async-library-track");
  const fake = fakeLibraryMusic({ importedTrack: imported, playing: STREAM_SONG });
  const adapter = makeJXAAdapter(fake.music);
  const previousDelay = global.delay;
  global.delay = () => fake.revealImportedTrack();
  try {
    const result = adapter.prepareLibraryTrack(STREAM_SONG);
    assert.equal(result.handle, imported);
    assert.equal(result.data.id, LIBRARY_SONG.id);
  } finally {
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }

  assert.equal(fake.calls.duplicate.length, 1);
  assert.equal(fake.calls.duplicate[0].track.tag, "current");
  assert.equal(fake.calls.duplicate[0].destination, fake.source);
  assert.notEqual(fake.calls.duplicate[0].destination, fake.libraryPlaylist);
  assert.equal(fake.calls.delays, 1);
  assert.ok(fake.calls.metadataQueries >= 3);
  assert.ok(fake.calls.idQueries >= 3);
  assert.equal(fake.calls.sourceReads, 1);
  assert.equal(fake.calls.libraryPlaylistReads, 1);
});

test("a slow cloud import finishes without a second save or duplicate import", () => {
  const imported = jxaTrack(LIBRARY_SONG);
  const fake = fakeLibraryMusic({ importedTrack: imported, playing: STREAM_SONG });
  const previousDelay = global.delay;
  const previousNow = Date.now;
  let elapsed = 0;
  Date.now = () => elapsed;
  global.delay = (seconds) => {
    elapsed += seconds * 1000;
    if (elapsed >= 45000) fake.revealImportedTrack();
  };
  try {
    const result = makeJXAAdapter(fake.music).prepareLibraryTrack(STREAM_SONG);
    assert.equal(result.data.id, LIBRARY_SONG.id);
    assert.equal(elapsed, 45000);
    assert.equal(fake.calls.duplicate.length, 1);
  } finally {
    Date.now = previousNow;
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }
});

test("an unavailable import has a bounded wait and never claims success", () => {
  const fake = fakeLibraryMusic({ playing: STREAM_SONG });
  const previousDelay = global.delay;
  const previousNow = Date.now;
  let elapsed = 0;
  Date.now = () => elapsed;
  global.delay = (seconds) => { elapsed += seconds * 1000; };
  try {
    assert.throws(
      () => makeJXAAdapter(fake.music).prepareLibraryTrack(STREAM_SONG),
      /Nothing was added to your playlists/
    );
    assert.equal(elapsed, 90000);
    assert.equal(fake.calls.duplicate.length, 1);
  } finally {
    Date.now = previousNow;
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }
});

test("ensureMonth reuses one exact existing playlist", () => {
  const existing = playlist("M", "October 2026");
  const adapter = mockAdapter({ playlists: [existing] });
  const result = executeRequest({ command: "ensureMonth", monthName: "October 2026" }, adapter);

  assert.deepEqual(result, {
    ok: true,
    month: { id: "M", name: "October 2026", exists: true },
    created: false
  });
  assert.deepEqual(adapter.calls.create, []);
});

test("ensureMonth creates a missing month playlist once", () => {
  const adapter = mockAdapter({ createdID: "NEW-MONTH" });
  const result = executeRequest({ command: "ensureMonth", monthName: "October 2026" }, adapter);

  assert.deepEqual(result, {
    ok: true,
    month: { id: "NEW-MONTH", name: "October 2026", exists: true },
    created: true
  });
  assert.deepEqual(adapter.calls.create, ["October 2026"]);
});

test("add creates a missing month only after library preparation", () => {
  const favorites = playlist("A", "Favorites");
  const adapter = mockAdapter({ playlists: [favorites], createdID: "NEW-MONTH", libraryData: LIBRARY_SONG });
  const result = executeRequest(addRequest(), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(adapter.calls.create, ["October 2026"]);
  assert.deepEqual(adapter.calls.order.slice(0, 2), ["prepare", "create"]);
  assert.deepEqual(result.results.map((item) => [item.target, item.status]), [
    ["favorites", "added"],
    ["month", "added"]
  ]);
});

// A new Mac or a rebuilt library gives every playlist a new ID (for example
// after moving to a new Mac). The saved ID is then gone, but the playlist is not.
test("a saved Favorites ID that is gone is found again by the exact name", () => {
  const favorites = playlist("NEW-MAC-ID", "Favorites");
  const adapter = mockAdapter({ playlists: [favorites, playlist("B", "Favorites backup")] });
  const result = executeRequest(addRequest({ favoritesID: "OLD-MAC-ID", targets: ["favorites"] }), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(result.results, [{ target: "favorites", name: "Favorites", status: "added" }]);
  assert.deepEqual(adapter.calls.byID, ["OLD-MAC-ID"]);
  assert.deepEqual(adapter.calls.duplicate.map((call) => call.destination.id), ["NEW-MAC-ID"]);

  const snapshot = executeRequest({ command: "snapshot", monthName: "October 2026", favoritesID: "OLD-MAC-ID" }, adapter);
  assert.equal(snapshot.favorites.id, "NEW-MAC-ID");
  assert.equal(snapshot.favorites.exists, true);
});

test("a gone Favorites ID with two playlists of that name stops before any write", () => {
  const adapter = mockAdapter({ playlists: [playlist("A", "Favorites"), playlist("B", "Favorites")] });
  const result = executeRequest(addRequest({ favoritesID: "OLD-MAC-ID", targets: ["favorites"] }), adapter);

  assert.equal(result.ok, false);
  assert.match(result.error, /More than one/);
  assert.deepEqual(adapter.calls.prepare, []);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("no Favorites playlist at all is a clear error without writes", () => {
  const adapter = mockAdapter({ playlists: [playlist("M", "October 2026")] });
  const result = executeRequest(addRequest({ favoritesID: "OLD-MAC-ID" }), adapter);

  assert.equal(result.ok, false);
  assert.match(result.error, /No playlist named “Favorites” exists/);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("snapshot does not touch Music data when the app is closed", () => {
  const adapter = mockAdapter({ running: false });
  const result = executeRequest({ command: "snapshot", monthName: "October 2026" }, adapter);

  assert.deepEqual(result, {
    ok: true,
    running: false,
    playerState: "stopped",
    track: null,
    favorites: null,
    month: null
  });
  assert.deepEqual(adapter.calls.findLibrary, []);
  assert.deepEqual(adapter.calls.byName, []);
});

test("rejects smart, Genius, and folder playlists before preparation", () => {
  for (const kind of ["smart", "genius", "folder"]) {
    const adapter = mockAdapter({ playlists: [playlist("A", "Favorites", { [kind]: true })] });
    const result = executeRequest(addRequest({ targets: ["favorites"] }), adapter);
    assert.equal(result.ok, false, kind);
    assert.deepEqual(adapter.calls.prepare, [], kind);
    assert.deepEqual(adapter.calls.duplicate, [], kind);
  }
});


// Live radio (Music "urlTrack") reports no duration, e.g. "Chicken Fried" on 10 Nov 2026.
const RADIO_SONG = Object.freeze({
  id: "RADIO-STATION-1",
  name: "Chicken Fried",
  artist: "Zac Brown Band",
  album: "",
  duration: 0
});
const RADIO_LIBRARY = Object.freeze({
  id: "LIBRARY-CF",
  name: "Chicken Fried",
  artist: "Zac Brown Band",
  album: "The Foundation",
  duration: 238.147
});

test("JXA preparation finds the library copy of a durationless radio song", () => {
  const existing = jxaTrack(RADIO_LIBRARY, "radio-library-track");
  const otherArtist = jxaTrack({ ...RADIO_LIBRARY, id: "LIB-OTHER", artist: "Someone Else" });
  const fake = fakeLibraryMusic({ initialTracks: [otherArtist, existing] });
  const adapter = makeJXAAdapter(fake.music);
  const result = adapter.prepareLibraryTrack(RADIO_SONG);

  assert.equal(result.handle, existing);
  assert.equal(result.data.id, RADIO_LIBRARY.id);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("a durationless radio song prefers the library version on the same album", () => {
  const live = jxaTrack({ ...RADIO_LIBRARY, id: "LIB-LIVE", album: "Live Album", duration: 260 });
  const studio = jxaTrack(RADIO_LIBRARY, "studio");
  const fake = fakeLibraryMusic({ initialTracks: [live, studio] });
  const adapter = makeJXAAdapter(fake.music);
  const result = adapter.prepareLibraryTrack({ ...RADIO_SONG, album: "The Foundation" });

  assert.equal(result.handle, studio);
});

test("a radio song with several library versions: the named album decides, a live album is left out, a tie is listed", () => {
  const studio = { ...RADIO_LIBRARY }, other = { ...RADIO_LIBRARY, id: "LIB-OTHER", album: "Other Album", duration: 260 };
  const prepare = (tracks, song) => {
    const fake = fakeLibraryMusic({ initialTracks: tracks.map((item) => jxaTrack(item)) });
    try { return makeJXAAdapter(fake.music).prepareLibraryTrack(song); } finally { assert.deepEqual(fake.calls.duplicate, []); }
  };
  assert.equal(prepare([studio, other], { ...RADIO_SONG, album: "Other Album" }).data.id, "LIB-OTHER");
  assert.equal(prepare([studio, { ...other, album: "Live at Home" }], { ...RADIO_SONG, album: "" }).data.id, studio.id);
  assert.throws(() => prepare([studio, other], { ...RADIO_SONG, album: "" }), (error) => error.code === 9001 && error.versions.length === 2);
});

function withFakeDelay(fake, run) {
  const previousDelay = global.delay;
  global.delay = () => fake.revealImportedTrack();
  try { return run(); } finally {
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }
}

// "Drummer Boy (feat. Busta Rhymes)" on 15 Nov 2026: radio song not yet in the library.
const RADIO_NEW = Object.freeze({
  id: "RADIO-STATION-2",
  name: "Drummer Boy (feat. Busta Rhymes)",
  artist: "Justin Bieber",
  album: "Under The Mistletoe (Deluxe Edition)",
  duration: 0
});
const RADIO_NEW_LIBRARY = Object.freeze({ ...RADIO_NEW, id: "LIBRARY-DB", duration: 225.333 });

test("a durationless radio song missing from the library is imported once and verified", () => {
  const imported = jxaTrack(RADIO_NEW_LIBRARY, "imported-radio-track");
  const fake = fakeLibraryMusic({ importedTrack: imported, playing: RADIO_NEW });
  const adapter = makeJXAAdapter(fake.music);
  const result = withFakeDelay(fake, () => adapter.prepareLibraryTrack(RADIO_NEW));

  assert.equal(result.handle, imported);
  assert.equal(result.data.id, RADIO_NEW_LIBRARY.id);
  assert.equal(fake.calls.duplicate.length, 1);
  assert.equal(fake.calls.duplicate[0].track.tag, "current");
  assert.equal(fake.calls.duplicate[0].destination, fake.source);
});

test("a radio song already in the library on the same album is reused without importing", () => {
  const existing = jxaTrack(RADIO_NEW_LIBRARY, "existing");
  const fake = fakeLibraryMusic({ initialTracks: [existing], playing: RADIO_NEW });
  const result = makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW);
  assert.equal(result.handle, existing);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("a radio song on another album in the library is not taken for the playing recording", () => {
  const otherAlbum = jxaTrack({ ...RADIO_NEW_LIBRARY, id: "LIB-OTHER-ALBUM", album: "My World 2.0" }, "other");
  const imported = jxaTrack(RADIO_NEW_LIBRARY, "imported");
  const fake = fakeLibraryMusic({ initialTracks: [otherAlbum], importedTrack: imported, playing: RADIO_NEW });
  const result = withFakeDelay(fake, () => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW));
  assert.equal(result.handle, imported);
  assert.equal(fake.calls.duplicate.length, 1);
});

test("a radio import stops when the station moves on during the import", () => {
  const next = { ...RADIO_NEW, name: "Mistletoe" };
  const fake = fakeLibraryMusic({
    importedTrack: jxaTrack(RADIO_NEW_LIBRARY),
    playing: (calls) => (calls.duplicate.length ? next : RADIO_NEW)
  });
  // The import had already taken the clicked song: its new library row with
  // the right title, artist and album is what counts, not what plays now.
  const result = withFakeDelay(fake, () => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW));
  assert.equal(result.data.id, RADIO_NEW_LIBRARY.id);
  assert.equal(fake.calls.duplicate.length, 1);
});

test("a radio import that caught the next song instead ends soon and adds nothing", () => {
  const next = { ...RADIO_NEW, name: "Mistletoe" };
  const fake = fakeLibraryMusic({
    importedTrack: jxaTrack({ ...RADIO_NEW_LIBRARY, id: "LIBRARY-NEXT", name: "Mistletoe" }),
    playing: (calls) => (calls.duplicate.length ? next : RADIO_NEW)
  });
  const previousDelay = global.delay;
  const previousNow = Date.now;
  let elapsed = 0;
  Date.now = () => elapsed;
  global.delay = (seconds) => { elapsed += seconds * 1000; fake.revealImportedTrack(); };
  try {
    assert.throws(() => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW),
      /radio moved on in the moment Music was adding “Drummer Boy/);
    assert.equal(elapsed, 15000);
    assert.equal(fake.calls.duplicate.length, 1);
  } finally {
    Date.now = previousNow;
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }
});

test("a radio import does not start when the station already moved on", () => {
  const fake = fakeLibraryMusic({ playing: { ...RADIO_NEW, name: "Mistletoe" } });
  assert.throws(() => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW), /was on the radio and has ended/);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("an unavailable radio import has a bounded wait and never claims success", () => {
  const fake = fakeLibraryMusic({ playing: RADIO_NEW });
  const previousDelay = global.delay;
  const previousNow = Date.now;
  let elapsed = 0;
  Date.now = () => elapsed;
  global.delay = (seconds) => { elapsed += seconds * 1000; };
  try {
    assert.throws(() => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW),
      /Nothing was added to your playlists/);
    assert.equal(elapsed, 90000);
    assert.equal(fake.calls.duplicate.length, 1);
  } finally {
    Date.now = previousNow;
    if (previousDelay === undefined) delete global.delay;
    else global.delay = previousDelay;
  }
});

test("snapshot never reports a radio song as added when it has no library copy", () => {
  // The station ID is shared by every song on the station, so it must never
  // decide membership, even if a playlist row happens to carry it.
  const favorites = playlist("A", "Favorites", { tracks: [RADIO_NEW.id] });
  const month = playlist("M", "November 2026", { tracks: [RADIO_NEW.id] });
  const adapter = mockAdapter({ currentTrack: RADIO_NEW, libraryTrack: null, playlists: [favorites, month] });
  const result = executeRequest({ command: "snapshot", monthName: "November 2026" }, adapter);

  assert.equal(result.ok, true);
  assert.equal(result.favorites.contains, false);
  assert.equal(result.month.contains, false);
  assert.deepEqual(adapter.calls.contains, []);
});

test("one save adds a radio song missing from the library to both playlists once", () => {
  const imported = trackRecord(RADIO_NEW_LIBRARY, { importedLibrary: true });
  let inLibrary = false;
  const adapter = mockAdapter({
    currentTrack: RADIO_NEW,
    findLibraryTrack: () => (inLibrary ? imported : null),
    prepareLibraryTrack: () => { inLibrary = true; return imported; },
    libraryTrack: imported,
    playlists: [playlist("A", "Favorites"), playlist("M", "November 2026")]
  });
  const request = addRequest({ monthName: "November 2026", track: { ...RADIO_NEW } });

  const first = executeRequest(request, adapter);
  assert.deepEqual(first.results.map((item) => item.status), ["added", "added"]);
  assert.equal(adapter.calls.prepare.length, 1);
  assert.equal(adapter.calls.duplicate.length, 2);
  assert.ok(adapter.calls.duplicate.every((call) => call.source === imported.handle));

  const second = executeRequest(request, adapter);
  assert.deepEqual(second.results.map((item) => item.status), ["alreadyPresent", "alreadyPresent"]);
  assert.equal(adapter.calls.duplicate.length, 2);

  const snap = executeRequest({ command: "snapshot", monthName: "November 2026" }, adapter);
  assert.equal(snap.favorites.contains, true);
  assert.equal(snap.month.contains, true);
});

test("add saves a durationless radio song through its library copy", () => {
  const library = trackRecord(RADIO_LIBRARY, { librarySource: true });
  const adapter = mockAdapter({
    currentTrack: RADIO_SONG,
    libraryTrack: library,
    playlists: [playlist("A", "Favorites"), playlist("M", "November 2026")]
  });
  const result = executeRequest(addRequest({ monthName: "November 2026", track: { ...RADIO_SONG } }), adapter);

  assert.equal(result.ok, true);
  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.ok(adapter.playlists.every((item) => item.tracks.has(RADIO_LIBRARY.id)));
});

test("add still rejects an unrelated library song for a durationless radio song", () => {
  const adapter = mockAdapter({
    currentTrack: RADIO_SONG,
    libraryTrack: trackRecord({ ...RADIO_LIBRARY, name: "Toes" }),
    playlists: [playlist("A", "Favorites")]
  });
  const result = executeRequest(addRequest({ track: { ...RADIO_SONG }, targets: ["favorites"] }), adapter);

  assert.equal(result.results[0].status, "failed");
  assert.deepEqual(adapter.calls.duplicate, []);
});

// "Uncertain, TX (Spanish Version)" on 16 Nov 2026: a song of the Apple Music
// playlist "New Music", which is saved in the library. Music lists it as a
// shared track, answers "Message not understood" (-1708) when asked to
// duplicate it to the library source, and accepts the library playlist. The
// library copy keeps the same ID.
const SHARED_SONG = Object.freeze({
  id: "2DB95FC7E48C0032",
  name: "Uncertain, TX (Spanish Version)",
  artist: "Kacey Musgraves & Intocable",
  album: "Middle of Nowhere Vol. 2: Tex Mex Tapes",
  duration: 213.926
});
const notUnderstood = () => appleEventError("Message not understood.", -1708);

test("a saved Apple Music playlist song is added through the library playlist when the source refuses", () => {
  const imported = jxaTrack(SHARED_SONG, "library-row");
  const fake = fakeLibraryMusic({
    importedTrack: imported, playing: SHARED_SONG,
    refuse: (destination) => destination.kind === "library-playlist" ? null : notUnderstood()
  });
  const adapter = makeJXAAdapter(fake.music);
  const result = withFakeDelay(fake, () => adapter.prepareLibraryTrack(SHARED_SONG));

  assert.equal(result.handle, imported);
  assert.equal(result.data.id, SHARED_SONG.id);
  assert.deepEqual(fake.calls.duplicate.map((call) => call.destination), [fake.source, fake.libraryPlaylist]);
  assert.ok(fake.calls.duplicate.every((call) => call.track.tag === "current"));
});

test("one save puts a saved-playlist song into the library and both playlists once", () => {
  const imported = jxaTrack(SHARED_SONG, "library-row");
  const fake = fakeLibraryMusic({
    importedTrack: imported, playing: SHARED_SONG,
    refuse: (destination) => destination.kind === "library-playlist" ? null : notUnderstood()
  });
  const jxa = makeJXAAdapter(fake.music);
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "November 2026");
  const adapter = mockAdapter({
    playlists: [favorites, month], currentTrack: SHARED_SONG,
    libraryTrack: trackRecord(SHARED_SONG, imported),
    prepareLibraryTrack: (source) => withFakeDelay(fake, () => jxa.prepareLibraryTrack(source))
  });
  const request = addRequest({ monthName: "November 2026", track: { ...SHARED_SONG } });

  const first = executeRequest(request, adapter);
  assert.deepEqual(first.results.map((item) => item.status), ["added", "added"]);
  const second = executeRequest(request, adapter);
  assert.deepEqual(second.results.map((item) => item.status), ["alreadyPresent", "alreadyPresent"]);

  assert.deepEqual([...favorites.tracks], [SHARED_SONG.id]);
  assert.deepEqual([...month.tracks], [SHARED_SONG.id]);
  // The second save finds the library copy and does not import again.
  assert.equal(fake.calls.duplicate.length, 2);
  assert.equal(adapter.calls.duplicate.length, 2);
});

test("when Music refuses both library destinations the error is readable and nothing is written", () => {
  const fake = fakeLibraryMusic({ playing: SHARED_SONG, refuse: notUnderstood });
  const jxa = makeJXAAdapter(fake.music);
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "November 2026");
  const adapter = mockAdapter({
    playlists: [favorites, month], currentTrack: SHARED_SONG,
    prepareLibraryTrack: (source) => jxa.prepareLibraryTrack(source)
  });
  const result = executeRequest(addRequest({ monthName: "November 2026", track: { ...SHARED_SONG } }), adapter);

  assert.equal(result.ok, true);
  assert.equal(fake.calls.duplicate.length, 2);
  result.results.forEach((item) => {
    assert.equal(item.status, "failed");
    assert.match(item.message, /Music refused to add this song to your library \(Message not understood\.\)/);
    assert.match(item.message, /Add to Library/);
    assert.equal(item.code, -1708);
  });
  assert.deepEqual(adapter.calls.duplicate, []);
  assert.equal(favorites.tracks.size + month.tracks.size, 0);
});

test("a timed-out library import is not sent a second time", () => {
  const fake = fakeLibraryMusic({ playing: SHARED_SONG, refuse: () => appleEventError("AppleEvent timed out.", -1712) });
  assert.throws(
    () => makeJXAAdapter(fake.music).prepareLibraryTrack(SHARED_SONG),
    (error) => error.errorNumber === -1712
  );
  assert.equal(fake.calls.duplicate.length, 1);
});

test("a radio song falls back to the library playlist when the source refuses", () => {
  const imported = jxaTrack(RADIO_NEW_LIBRARY, "imported-radio-track");
  const fake = fakeLibraryMusic({
    importedTrack: imported, playing: RADIO_NEW,
    refuse: (destination) => destination.kind === "library-playlist" ? null : notUnderstood()
  });
  const result = withFakeDelay(fake, () => makeJXAAdapter(fake.music).prepareLibraryTrack(RADIO_NEW));

  assert.equal(result.data.id, RADIO_NEW_LIBRARY.id);
  assert.deepEqual(fake.calls.duplicate.map((call) => call.destination), [fake.source, fake.libraryPlaylist]);
});

test("a song already in one playlist is added only to the other", () => {
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "November 2026", { tracks: [SHARED_SONG.id] });
  const adapter = mockAdapter({
    playlists: [favorites, month], currentTrack: SHARED_SONG, libraryData: SHARED_SONG
  });
  const result = executeRequest(addRequest({ monthName: "November 2026", track: { ...SHARED_SONG } }), adapter);

  assert.deepEqual(result.results.map((item) => [item.target, item.status]),
    [["favorites", "added"], ["month", "alreadyPresent"]]);
  assert.deepEqual(adapter.calls.duplicate.map((call) => call.destination.id), ["A"]);
  assert.deepEqual([...month.tracks], [SHARED_SONG.id]);
});

test("a missing Automation permission is reported with where to allow it", () => {
  const adapter = mockAdapter();
  adapter.isRunning = () => { throw appleEventError("Not authorized to send Apple events to Music.", -1743); };
  for (const command of ["nowPlaying", "snapshot", "ensureMonth"]) {
    const result = executeRequest({ command, monthName: "November 2026" }, adapter);
    assert.equal(result.ok, false);
    assert.equal(result.code, -1743);
    assert.match(result.error, /Privacy & Security → Automation/);
  }
  const save = executeRequest(addRequest(), adapter);
  assert.equal(save.code, -1743);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("a Music that does not answer in time is reported as busy, not as a save", () => {
  const adapter = mockAdapter({ playlists: [playlist("A", "Favorites"), playlist("M", "October 2026")] });
  adapter.duplicateTrack = () => { throw appleEventError("AppleEvent timed out.", -1712); };
  const result = executeRequest(addRequest(), adapter);

  result.results.forEach((item) => {
    assert.equal(item.status, "failed");
    assert.equal(item.code, -1712);
    assert.match(item.message, /did not answer in time/);
  });
});

test("saving while Music is closed changes nothing and says so", () => {
  const adapter = mockAdapter({ running: false });
  const result = executeRequest(addRequest(), adapter);

  assert.deepEqual(result, { ok: false, error: "Apple Music is not running." });
  assert.equal(adapter.calls.currentTrack, 0);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("an unknown Music error keeps its text and number", () => {
  const adapter = mockAdapter();
  adapter.playerState = () => { throw appleEventError("Something odd happened.", -50); };
  const result = executeRequest({ command: "nowPlaying", monthName: "November 2026" }, adapter);

  assert.deepEqual(result, { ok: false, error: "Something odd happened. (Music error -50)", code: -50 });
});

// ---------------------------------------------------------------------------
// Song changes around a save (16 November 2026). The save is for the song the
// user clicked; what Music plays by the time the helper runs must not matter.

const { sameTrack, sameText } = require(path.join(__dirname, "../Resources/MusicBridge.js"));

// "LEVII'S JEANS" by "Beyoncé & Post Malone": Music spells é as one character.
// The app's hand-off to the helper used to turn it into "e" + combining accent,
// and the helper then took the same song for another one.
const LEVIIS = Object.freeze({
  id: "C2EE6ABAF44E762E", name: "LEVII'S JEANS", artist: "Beyonc\u00e9 & Post Malone",
  album: "COWBOY CARTER", duration: 257.699, playlistID: "08D7C16738BCE811"
});
const decomposed = (track) => ({ ...track, artist: track.artist.normalize("NFD"), name: track.name.normalize("NFD"),
  album: track.album.normalize("NFD") });
const OTHER = Object.freeze({ id: "OTHER-1", name: "Bulletproof", artist: "La Roux", album: "La Roux", duration: 205 });

function saveThroughJXA(fakeOptions, request, playlistOptions = {}) {
  const fake = fakeLibraryMusic(fakeOptions);
  const jxa = makeJXAAdapter(fake.music);
  const favorites = playlist("A", "Favorites", { tracks: playlistOptions.favorites || [] });
  const month = playlist("M", "November 2026", { tracks: playlistOptions.month || [] });
  const adapter = mockAdapter({
    playlists: [favorites, month], currentTrack: OTHER,
    prepareLibraryTrack: (expected) => withFakeDelay(fake, () => jxa.prepareLibraryTrack(expected))
  });
  // Playlist writes use the ID of the track the JXA layer prepared.
  adapter.duplicateTrack = (source, destination) => {
    adapter.calls.duplicate.push({ source, destination });
    destination.tracks.add(source.persistentID());
    return { id: source.persistentID() };
  };
  const run = () => executeRequest({ command: "add", monthName: "November 2026", targets: ["favorites", "month"], ...request }, adapter);
  return { fake, adapter, favorites, month, run, result: run() };
}

test("accented letters compare equal in either spelling", () => {
  assert.notEqual(LEVIIS.artist, decomposed(LEVIIS).artist);
  assert.equal(sameText(LEVIIS.artist, decomposed(LEVIIS).artist), true);
  assert.equal(sameTrack(LEVIIS, decomposed(LEVIIS)), true);
  assert.equal(sameText("Beyonce", LEVIIS.artist), false);
  assert.equal(sameTrack(LEVIIS, { ...LEVIIS, name: "Another song" }), false);
});

test("a song with an accented artist is saved when the request spells the accent the other way", () => {
  const { result, month, favorites, fake } = saveThroughJXA(
    { initialTracks: [jxaTrack(LEVIIS, "library")], playing: LEVIIS },
    { track: decomposed(LEVIIS), targets: ["month"] }, { favorites: [LEVIIS.id] });

  assert.deepEqual(result.results, [{ target: "month", name: "November 2026", status: "added" }]);
  assert.deepEqual([...month.tracks], [LEVIIS.id]);
  assert.deepEqual([...favorites.tracks], [LEVIIS.id]);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("an accented title missing under one spelling is found under the other", () => {
  const cafe = { id: "CAFE-1", name: "Caf\u00e9 del Mar", artist: "Energy 52", album: "Caf\u00e9 del Mar", duration: 400 };
  const stored = jxaTrack({ ...cafe, id: "LIB-CAFE" }, "library");
  const fake = fakeLibraryMusic({ initialTracks: [stored] });
  const found = makeJXAAdapter(fake.music).findLibraryTrack(decomposed(cafe));

  assert.equal(found.handle, stored);
});

test("a library song is saved after Music moved on between the click and the save", () => {
  const { result, favorites, month, fake } = saveThroughJXA(
    { initialTracks: [jxaTrack(LEVIIS, "library")], playing: OTHER }, { track: { ...LEVIIS } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(result.track.name, "LEVII'S JEANS");
  assert.deepEqual([...favorites.tracks], [LEVIIS.id]);
  assert.deepEqual([...month.tracks], [LEVIIS.id]);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("fast skipping: a different song at every look still saves the clicked library song once", () => {
  let look = 0;
  const { result, favorites, month, run } = saveThroughJXA(
    { initialTracks: [jxaTrack(LEVIIS, "library")], playing: () => ({ ...OTHER, id: `SKIP-${look++}`, name: `Skip ${look}` }) },
    { track: { ...LEVIIS } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.deepEqual(run().results.map((item) => item.status), ["alreadyPresent", "alreadyPresent"]);
  assert.deepEqual([...favorites.tracks], [LEVIIS.id]);
  assert.deepEqual([...month.tracks], [LEVIIS.id]);
});

test("a library song is saved when Music was stopped and has no current song", () => {
  const { result, month } = saveThroughJXA(
    { initialTracks: [jxaTrack(LEVIIS, "library")], playing: null }, { track: { ...LEVIIS }, targets: ["month"] });

  assert.deepEqual(result.results.map((item) => item.status), ["added"]);
  assert.deepEqual([...month.tracks], [LEVIIS.id]);
});

test("a song already in one playlist is added to the other only, also after a song change", () => {
  const { result, favorites, month, adapter } = saveThroughJXA(
    { initialTracks: [jxaTrack(LEVIIS, "library")], playing: OTHER }, { track: { ...LEVIIS } }, { favorites: [LEVIIS.id] });

  assert.deepEqual(result.results.map((item) => [item.target, item.status]),
    [["favorites", "alreadyPresent"], ["month", "added"]]);
  assert.equal(adapter.calls.duplicate.length, 1);
  assert.deepEqual([...favorites.tracks], [LEVIIS.id]);
  assert.deepEqual([...month.tracks], [LEVIIS.id]);
});

// A song of a saved Apple Music playlist that is not in the library yet.
const NEW_SHARED = Object.freeze({
  id: "4CE8C34BEEF058A6", name: "Soy Asi 2 (feat. Victor Cardenas)", artist: "Pitbull, Wiz Khalifa & IAmChino",
  album: "PITCOIN", duration: 170.405, playlistID: "DE6E9A6A9DC8DDDA"
});
const libraryPlaylistOnly = (destination) => destination.kind === "library-playlist" ? null : notUnderstood();

test("a song not in the library is found in its playlist after Music moved on, and saved once", () => {
  const inPlaylist = jxaTrack(NEW_SHARED, "playlist-row");
  const { result, favorites, month, fake, run } = saveThroughJXA({
    importedTrack: jxaTrack(NEW_SHARED, "library-row"), playing: OTHER, refuse: libraryPlaylistOnly,
    playlists: [{ id: NEW_SHARED.playlistID, tracks: [inPlaylist] }], currentPlaylistID: "SOME-OTHER-PLAYLIST"
  }, { track: { ...NEW_SHARED } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.ok(fake.calls.duplicate.every((call) => call.track === inPlaylist));
  assert.deepEqual(run().results.map((item) => item.status), ["alreadyPresent", "alreadyPresent"]);
  assert.equal(fake.calls.duplicate.length, 2); // source refused, library playlist accepted; no second import
  assert.deepEqual([...favorites.tracks], [NEW_SHARED.id]);
  assert.deepEqual([...month.tracks], [NEW_SHARED.id]);
});

test("without a remembered playlist the playlist that plays now is searched", () => {
  const inPlaylist = jxaTrack(NEW_SHARED, "playlist-row");
  const { result, fake } = saveThroughJXA({
    importedTrack: jxaTrack(NEW_SHARED, "library-row"), playing: OTHER,
    playlists: [{ id: "NOW-PLAYING-LIST", tracks: [inPlaylist] }], currentPlaylistID: "NOW-PLAYING-LIST"
  }, { track: { ...NEW_SHARED, playlistID: undefined } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(fake.calls.duplicate[0].track, inPlaylist);
});

test("the last seconds of a song: Music moves on during the library import and the save completes", () => {
  const { result, favorites, month, fake } = saveThroughJXA({
    importedTrack: jxaTrack(NEW_SHARED, "library-row"),
    playing: (calls) => (calls.duplicate.length ? OTHER : NEW_SHARED)
  }, { track: { ...NEW_SHARED } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(fake.calls.duplicate[0].track.tag, "current");
  assert.deepEqual([...favorites.tracks], [NEW_SHARED.id]);
  assert.deepEqual([...month.tracks], [NEW_SHARED.id]);
});

test("Music paused or stopped mid-save does not stop a save that has its song", () => {
  // Stopped right after the import started: no current track any more.
  const { result, month } = saveThroughJXA({
    importedTrack: jxaTrack(NEW_SHARED, "library-row"),
    playing: (calls) => (calls.duplicate.length ? null : NEW_SHARED)
  }, { track: { ...NEW_SHARED } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.deepEqual([...month.tracks], [NEW_SHARED.id]);
});

test("the same title on another album in the library is not taken for the clicked song", () => {
  const otherAlbum = jxaTrack({ ...NEW_SHARED, id: "LIB-OTHER-ALBUM", album: "Greatest Hits", duration: 171 }, "other-album");
  const inPlaylist = jxaTrack(NEW_SHARED, "playlist-row");
  const { result, favorites, month, fake } = saveThroughJXA({
    initialTracks: [otherAlbum], importedTrack: jxaTrack(NEW_SHARED, "library-row"), playing: OTHER,
    playlists: [{ id: NEW_SHARED.playlistID, tracks: [inPlaylist] }]
  }, { track: { ...NEW_SHARED } });

  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(fake.calls.duplicate[0].track, inPlaylist);
  assert.deepEqual([...favorites.tracks], [NEW_SHARED.id]);
  assert.deepEqual([...month.tracks], [NEW_SHARED.id]);
});

test("a playlist row with the clicked ID but another title is never imported", () => {
  const impostor = jxaTrack({ ...NEW_SHARED, name: "Something else" }, "impostor");
  const { result, fake, favorites, month } = saveThroughJXA({
    playing: OTHER, playlists: [{ id: NEW_SHARED.playlistID, tracks: [impostor] }]
  }, { track: { ...NEW_SHARED } });

  assert.deepEqual(fake.calls.duplicate, []);
  result.results.forEach((item) => assert.equal(item.status, "failed"));
  assert.equal(favorites.tracks.size + month.tracks.size, 0);
});

test("a song that is neither in the library nor reachable any more gets an exact reason, never a vague one", () => {
  const { result, fake, adapter } = saveThroughJXA({ playing: OTHER }, { track: { ...NEW_SHARED, playlistID: undefined } });

  assert.deepEqual(fake.calls.duplicate, []);
  assert.deepEqual(adapter.calls.duplicate, []);
  result.results.forEach((item) => {
    assert.equal(item.status, "failed");
    assert.match(item.message, /“Soy Asi 2 \(feat\. Victor Cardenas\)” is not in your library, and Music no longer has it at hand/);
    assert.doesNotMatch(item.message, /current song changed/i);
  });
});

test("a radio song that ended before the save names the song and the reason", () => {
  const { result, fake } = saveThroughJXA({ playing: { ...RADIO_NEW, name: "Mistletoe" } }, { track: { ...RADIO_NEW } });

  assert.deepEqual(fake.calls.duplicate, []);
  result.results.forEach((item) => {
    assert.match(item.message, /“Drummer Boy \(feat\. Busta Rhymes\)” was on the radio and has ended/);
    assert.doesNotMatch(item.message, /current song changed/i);
  });
});

test("a radio song that ended is still saved when it is already in the library", () => {
  const { result, month, fake } = saveThroughJXA(
    { initialTracks: [jxaTrack(RADIO_NEW_LIBRARY, "library")], playing: { ...RADIO_NEW, name: "Mistletoe" } },
    { track: { ...RADIO_NEW }, targets: ["month"] });

  assert.deepEqual(result.results.map((item) => item.status), ["added"]);
  assert.deepEqual([...month.tracks], [RADIO_NEW_LIBRARY.id]);
  assert.deepEqual(fake.calls.duplicate, []);
});

test("the playing song is reported with the playlist it plays from", () => {
  const fake = fakeLibraryMusic({ playing: NEW_SHARED, currentPlaylistID: "DE6E9A6A9DC8DDDA" });
  fake.music.running = () => true;
  fake.music.playerState = () => "playing";
  const result = executeRequest({ command: "nowPlaying", monthName: "November 2026" }, makeJXAAdapter(fake.music));

  assert.equal(result.track.playlistID, "DE6E9A6A9DC8DDDA");
  assert.equal(result.track.id, NEW_SHARED.id);
});

test("no save message says the song changed", () => {
  const source = require("node:fs").readFileSync(path.join(__dirname, "../Resources/MusicBridge.js"), "utf8");
  assert.doesNotMatch(source, /current song changed/i);
});

// Music 1.7.2 on macOS 27.2.1 answers JXA's `userPlaylists.push(UserPlaylist(...))`
// with "Can't convert types" (-1700), so "December 2026" was never created and
// every save to the month failed from 1 December 2026 on.
function fakePlaylistMusic({ makeError = null, pushError = null } = {}) {
  const calls = { make: [], push: [] };
  const made = [];
  function jxaPlaylist(name, id) {
    return { persistentID: () => id, name: () => name, smart: () => false, genius: () => false,
      class: () => "userPlaylist", specialKind: () => "none" };
  }
  const music = {
    make: (spec) => {
      calls.make.push(spec);
      if (makeError) throw makeError;
      const item = jxaPlaylist(spec.withProperties.name, `MADE-${calls.make.length}`);
      made.push(item);
      return item;
    },
    UserPlaylist: (properties) => ({ properties }),
    userPlaylists: {
      push: (item) => {
        calls.push.push(item.properties.name);
        if (pushError) throw pushError;
        Object.assign(item, jxaPlaylist(item.properties.name, `PUSHED-${calls.push.length}`));
      }
    }
  };
  return { music, calls, made };
}

test("a month playlist is created with Music's make command, which works where push fails", () => {
  const fake = fakePlaylistMusic({ pushError: appleEventError("Can't convert types.", -1700) });
  const adapter = makeJXAAdapter(fake.music);
  const created = adapter.createUserPlaylist("December 2026");

  assert.deepEqual(fake.calls.make, [{ new: "userPlaylist", withProperties: { name: "December 2026" } }]);
  assert.deepEqual(fake.calls.push, []);
  assert.equal(adapter.playlistInfo(created).name, "December 2026");
  assert.equal(adapter.playlistInfo(created).id, "MADE-1");
});

test("a Music that does not understand make still gets its month playlist through push", () => {
  const fake = fakePlaylistMusic({ makeError: appleEventError("Message not understood.", -1708) });
  const created = makeJXAAdapter(fake.music).createUserPlaylist("December 2026");

  assert.deepEqual(fake.calls.push, ["December 2026"]);
  assert.equal(created.persistentID(), "PUSHED-1");
});

test("a month playlist is not created twice after Music timed out on make", () => {
  const fake = fakePlaylistMusic({ makeError: appleEventError("AppleEvent timed out.", -1712) });
  assert.throws(() => makeJXAAdapter(fake.music).createUserPlaylist("December 2026"), (error) => error.errorNumber === -1712);
  assert.deepEqual(fake.calls.push, []);
});

// Songs in a podcast episode that has a song list, played in Podcasts.

const EPISODE = "radio-show-2026-12-03-23-58-16";
const LISTS = "/lists";
const SONGS = [
  { start: 0 },
  { start: 2, title: "Opening Song", artist: "First Artist", link: "https://music.apple.com/ch/album/opening/1?i=2&uo=4" },
  { start: 210, title: "Déjà vu", artist: "Beyoncé", link: "https://music.apple.com/ch/album/deja-vu/3?i=4&uo=4" },
  { start: 400 },
  { start: 420, title: "Last Song", artist: "Last Artist", link: "https://music.apple.com/ch/search?term=Last+Song+Last+Artist" }
];

function chartPlayback(overrides = {}) {
  return { app: "com.apple.podcasts", playing: true, episode: EPISODE, elapsed: 215, timestamp: 1000000,
    rate: 1, duration: 3882, ...overrides };
}

function podcastAdapter(options = {}) {
  return mockAdapter({ playerState: "paused", now: 1000000, podcast: chartPlayback(),
    episodes: { [`${LISTS}/${EPISODE}`]: { version: 1, songs: SONGS } }, ...options });
}

const read = (adapter, command = "nowPlaying") =>
  executeRequest({ command, monthName: "December 2026", episodes: LISTS }, adapter);

test("the episode's position counts the time since Podcasts reported it, only while it plays", () => {
  assert.equal(episodePosition(chartPlayback(), 1060000), 275);
  assert.equal(episodePosition(chartPlayback({ rate: 1.5 }), 1060000), 305);
  assert.equal(episodePosition(chartPlayback({ playing: false }), 1060000), 215);
  assert.equal(episodePosition(chartPlayback({ playing: false, rate: 0 }), 1060000), 215);
  assert.equal(episodePosition(chartPlayback({ timestamp: 2000000 }), 1060000), 215, "a clock that jumped back adds nothing");
  assert.equal(episodePosition(chartPlayback({ timestamp: NaN }), 1060000), 215);
  assert.equal(episodePosition(chartPlayback(), 99000000), 3882, "never past the end");
  assert.equal(episodePosition(chartPlayback({ elapsed: undefined }), 1060000), null);
});

test("a position finds its song, and no song before the first one, in a gap or in a silent list", () => {
  assert.equal(songAt(SONGS, 0), null);
  assert.equal(songAt(SONGS, 1.9), null);
  assert.equal(songAt(SONGS, 2).title, "Opening Song");
  assert.equal(songAt(SONGS, 209.9).title, "Opening Song");
  assert.equal(songAt(SONGS, 210).title, "Déjà vu");
  assert.equal(songAt(SONGS, 410), null, "an entry without a song ends the one before it");
  assert.equal(songAt(SONGS, 1020).title, "Last Song");
  assert.equal(songAt(SONGS, 1021), null, "one song is never shown for an hour");
  assert.equal(songAt([], 5), null);
});

test("a chart episode in Podcasts is shown while Music is paused", () => {
  const result = read(podcastAdapter());
  assert.equal(result.playerState, "playing");
  assert.deepEqual(result.track, { id: `podcast:${EPISODE}:210`, name: "Déjà vu", artist: "Beyoncé", album: "", duration: 0,
    source: "podcasts", link: "https://music.apple.com/ch/album/deja-vu/3?i=4&uo=4" });
});

test("a paused episode keeps showing its song as paused", () => {
  const result = read(podcastAdapter({ podcast: chartPlayback({ playing: false, rate: 0 }), now: 9000000 }));
  assert.equal(result.playerState, "paused");
  assert.equal(result.track.name, "Déjà vu");
});

test("an episode's song is shown when Music is closed, without touching Music", () => {
  const adapter = podcastAdapter({ running: false });
  const result = read(adapter, "snapshot");
  assert.equal(result.running, false);
  assert.equal(result.track.name, "Déjà vu");
  assert.equal(result.favorites, null);
  assert.equal(adapter.calls.currentTrack + adapter.calls.findLibrary.length + adapter.calls.byName.length, 0);
});

test("Music that plays comes first and Podcasts is not looked at", () => {
  for (const playerState of ["playing", "fast forwarding", "rewinding", "unknown"]) {
    const adapter = podcastAdapter({ playerState });
    assert.equal(read(adapter).track.name, STREAM_SONG.name);
    assert.equal(adapter.calls.podcasts, undefined);
  }
});

test("without the app's request Podcasts is not looked at", () => {
  const adapter = podcastAdapter();
  assert.equal(executeRequest({ command: "nowPlaying" }, adapter).track.name, STREAM_SONG.name);
  assert.equal(adapter.calls.podcasts, undefined);
});

test("everything else in Podcasts or another app leaves Music's song and state as they are", () => {
  const cases = {
    "another podcast": { podcast: chartPlayback({ episode: "https://example.test/episode-1" }) },
    "a name that leaves the folder": { podcast: chartPlayback({ episode: "radio-show-../../secret-file" }) },
    "another app": { podcast: { app: "com.google.Chrome" } },
    "an episode without a list": { episodes: {} },
    "an empty list": { episodes: { [`${LISTS}/${EPISODE}`]: { version: 1, songs: [] } } },
    "before the first song": { podcast: chartPlayback({ elapsed: 0.5 }) },
    "a missing interface": { podcast: null },
    "a changed interface": { podcast: () => { throw new TypeError("undefined is not an object"); } }
  };
  for (const [name, options] of Object.entries(cases)) {
    for (const command of ["nowPlaying", "snapshot"]) {
      const result = read(podcastAdapter(options), command);
      const before = executeRequest({ command, monthName: "December 2026" }, podcastAdapter(options));
      delete result.podcastNote;
      assert.deepEqual(result, before, `${name}, ${command}`);
    }
  }
});

test("a link that is not an Apple Music page is dropped", () => {
  for (const link of ["https://example.test/x", "javascript:alert(1)", "https://music.apple.com.example.test/x", undefined]) {
    const result = read(podcastAdapter({ episodes: { [`${LISTS}/${EPISODE}`]: { songs: [{ start: 0, title: "A", artist: "B", link }] } } }));
    assert.equal(result.track.name, "A");
    assert.equal("link" in result.track, false);
  }
});

test("snapshot says whether an episode's song can be saved at all", () => {
  const favorites = playlist("A", "Favorites", { tracks: ["LIB"] });
  const inLibrary = read(podcastAdapter({ playlists: [favorites], libraryTrack: trackRecord({ ...LIBRARY_SONG, id: "LIB" }) }), "snapshot");
  assert.equal(inLibrary.reachable, true);
  assert.equal(inLibrary.favorites.contains, true);
  const inPlaylist = read(podcastAdapter({ playlists: [favorites], libraryTrack: null, savedPlaylistTrack: trackRecord(STREAM_SONG) }), "snapshot");
  assert.equal(inPlaylist.reachable, true);
  assert.equal(inPlaylist.favorites.contains, false);
  const nowhere = read(podcastAdapter({ playlists: [favorites], libraryTrack: null }), "snapshot");
  assert.equal(nowhere.reachable, false);
  assert.equal("reachable" in executeRequest({ command: "snapshot", monthName: "December 2026" }, mockAdapter()), false,
    "Music's own songs are unchanged");
});

// The JXA layer: one library song, saved Apple Music playlists.

const CHART_SONG = Object.freeze({ id: `podcast:${EPISODE}:210`, name: "Déjà vu", artist: "Beyoncé", album: "", duration: 0,
  source: "podcasts", link: "https://music.apple.com/ch/album/deja-vu/3?i=4&uo=4" });
const RECORDING = Object.freeze({ id: "ROW-1", name: "Déjà vu", artist: "Beyoncé", album: "B'Day", duration: 240.3 });

// `saved` is one array of songs per saved playlist, as Music answers.
function chartMusic(options, saved = []) {
  const fake = fakeLibraryMusic(options);
  fake.source.subscriptionPlaylists = { tracks: { whose: ({ name }) => {
    fake.calls.savedQueries = (fake.calls.savedQueries || 0) + 1;
    return saved.map((songs) => songs.filter((song) => song.name === name).map((song) => jxaTrack(song)));
  } } };
  return fake;
}

function withInstantDelay(fake, action) {
  const before = global.delay;
  global.delay = () => fake.revealImportedTrack();
  try { return action(); } finally { global.delay = before; }
}

test("an episode's song in the library is found by title and artist, in either accent spelling, without importing", () => {
  const { music, calls } = chartMusic({ initialTracks: [jxaTrack({ ...RECORDING, id: "LIB", name: RECORDING.name.normalize("NFD") })] });
  const adapter = makeJXAAdapter(music);
  assert.equal(adapter.prepareLibraryTrack(CHART_SONG).data.id, "LIB");
  assert.equal(calls.idQueries, 0, "an episode's song has no Music ID");
  assert.equal(calls.duplicate.length, 0);
});

// The real helper code with a library and two playlists that record writes.
function chartLibrary(tracks, { favorites = [], month = [], saved = [] } = {}) {
  const fake = chartMusic({ initialTracks: tracks.map((item) => jxaTrack(item)) }, saved);
  const lists = [playlist("A", "Favorites", { tracks: favorites }), playlist("M", "December 2026", { tracks: month })];
  const adapter = Object.assign(makeJXAAdapter(fake.music, { playback: () => chartPlayback({ playing: false }), songs: () => ({ songs: SONGS }) }), {
    isRunning: () => true, playerState: () => "paused", currentTrack: () => null, playlistInfo: (item) => item,
    findPlaylistsByName: (name) => lists.filter((item) => item.name === name),
    playlistContains: (item, track) => item.tracks.has(track.id),
    duplicateTrack: (track, item) => { item.tracks.add(track.persistentID()); return { id: track.persistentID() }; }
  });
  return { fake, adapter, favorites: lists[0].tracks, month: lists[1].tracks,
    add: (options = {}) => executeRequest(addRequest({ track: { ...CHART_SONG }, monthName: "December 2026", ...options }), adapter),
    snapshot: () => executeRequest({ command: "snapshot", monthName: "December 2026", episodes: LISTS }, adapter) };
}
const STUDIO = Object.freeze({ ...RECORDING, id: "L2" });
const HITS = Object.freeze({ ...RECORDING, id: "L1", album: "Greatest Hits", duration: 240.9 });
const SEARCH_SONG = Object.freeze({ ...CHART_SONG, link: "https://music.apple.com/ch/search?term=x" });

test("several versions and a direct link: nothing is written, and the answer lists the versions and every row with that title", () => {
  const library = chartLibrary([STUDIO, HITS, { ...RECORDING, id: "COVER", artist: "Somebody Else" }]);
  const result = library.add();
  assert.deepEqual(result.results.map((item) => [item.status, item.code]), [["failed", 9001], ["failed", 9001]]);
  assert.deepEqual(result.versions.map((item) => [item.id, item.album, item.duration]), [["L1", "Greatest Hits", 240.9], ["L2", "B'Day", 240.3]]);
  assert.deepEqual([...result.known].sort(), ["COVER", "L1", "L2"]);
  assert.equal(library.favorites.size + library.month.size + library.fake.calls.duplicate.length, 0);
  const read = library.snapshot();
  assert.deepEqual([read.ok, read.track.name, read.reachable, read.severalVersions, read.favorites.contains], [true, "Déjà vu", true, true, false]);
});

test("a playlist that has any version has the song: no second version there", () => {
  const library = chartLibrary([STUDIO, HITS], { favorites: ["L1"] });
  const open = library.add();
  assert.deepEqual(open.results.map((item) => item.status), ["alreadyPresent", "failed"]);
  assert.equal(open.versions.length, 2);
  assert.equal(library.snapshot().favorites.contains, true);
  const settled = library.add({ versionID: "L2" });
  assert.deepEqual(settled.results.map((item) => item.status), ["alreadyPresent", "added"]);
  assert.equal(settled.version, "B'Day");
  assert.deepEqual([[...library.favorites], [...library.month]], [["L1"], ["L2"]]);
});

test("the named version goes into both playlists", () => {
  const library = chartLibrary([STUDIO, HITS]);
  const result = library.add({ versionID: "L1" });
  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(result.version, "Greatest Hits");
  assert.deepEqual([[...library.favorites], [...library.month]], [["L1"], ["L1"]]);
});

test("copies of one recording are one version: no question, always the lowest ID", () => {
  for (const tracks of [[STUDIO, { ...STUDIO, id: "L0" }], [{ ...STUDIO, id: "L0" }, STUDIO]]) {
    const library = chartLibrary(tracks);
    const result = library.add();
    assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
    assert.deepEqual([...library.favorites], ["L0"]);
    assert.equal("severalVersions" in library.snapshot(), false);
  }
});

test("without a direct link a live or remix album is left out, the result names the album, and a real tie stays open", () => {
  for (const album of ["Live at Wembley", "Hits (Live)", "The Remixes", "MTV Unplugged"]) {
    const library = chartLibrary([STUDIO, { ...STUDIO, id: "L1", album }]);
    const result = library.add({ track: { ...SEARCH_SONG } });
    assert.deepEqual([result.version, ...library.month], ["B'Day", "L2"], album);
    assert.equal(chartLibrary([STUDIO, { ...STUDIO, id: "L1", album }]).add().results[0].code, 9001, "with a link Apple Music decides");
  }
  assert.equal(chartLibrary([STUDIO, HITS]).add({ track: { ...SEARCH_SONG } }).results[0].code, 9001);
  assert.equal(chartLibrary([STUDIO, { ...STUDIO, id: "L1", album: "Live Your Life" }]).add({ track: { ...SEARCH_SONG } }).results[0].code, 9001);
});

test("the copy Apple Music added is told apart from older versions of the same length", () => {
  const added = { ...RECORDING, id: "L0-NEW", album: "B'Day (Deluxe)", duration: 240.8 };
  const library = chartLibrary([STUDIO, HITS, added], { favorites: ["L1"] });
  const result = library.add({ track: { ...CATALOG_SONG }, known: ["L1", "L2"] });
  assert.deepEqual(result.results.map((item) => item.status), ["alreadyPresent", "added"]);
  assert.deepEqual([...library.month], ["L0-NEW"]);
  assert.deepEqual([result.inLibrary, result.version], [true, "B'Day (Deluxe)"]);
});

test("an episode's song in saved Apple Music playlists is added to the library once, without playing it", () => {
  const fake = chartMusic({ importedTrack: jxaTrack({ ...RECORDING, id: "ROW-2" }), playing: STREAM_SONG },
    [[RECORDING], [], [{ ...RECORDING, id: "ROW-2" }, { ...RECORDING, id: "COVER", artist: "Somebody Else" }]]);
  const made = withInstantDelay(fake, () => makeJXAAdapter(fake.music).prepareLibraryTrack(CHART_SONG));
  assert.equal(made.data.id, "ROW-2");
  assert.equal(fake.calls.duplicate.length, 1);
  assert.equal(fake.calls.duplicate[0].track.tag, "ROW-1");
});

test("different recordings in saved playlists are versions too, and the named one is added to the library", () => {
  const live = { ...RECORDING, id: "ROW-2", album: "Other Album", duration: 301 };
  const open = chartLibrary([], { saved: [[RECORDING], [live]] });
  const result = open.add();
  assert.deepEqual(result.versions.map((item) => item.id), ["ROW-1", "ROW-2"]);
  assert.deepEqual([result.results[0].code, result.known, open.fake.calls.duplicate.length], [9001, [], 0]);
  assert.deepEqual([open.snapshot().severalVersions, open.snapshot().favorites.contains], [true, false]);

  const fake = chartMusic({ importedTrack: jxaTrack(live) }, [[RECORDING], [live]]);
  const made = withInstantDelay(fake, () => makeJXAAdapter(fake.music).prepareLibraryTrack({ ...CHART_SONG, versionID: "ROW-2" }));
  assert.deepEqual([made.data.id, made.version, fake.calls.duplicate.length, fake.calls.duplicate[0].track.tag], ["ROW-2", "Other Album", 1, "ROW-2"]);
});

test("an episode's song that is nowhere on the Mac is never imported, whatever Music plays", () => {
  const { music, calls } = chartMusic({ playing: { ...CHART_SONG, id: "RADIO" } }, [[]]);
  const result = executeRequest(addRequest({ track: { ...CHART_SONG }, monthName: "December 2026", targets: ["month"] }),
    { ...makeJXAAdapter(music), isRunning: () => true, findPlaylistsByName: (name) => [{ id: name, name }], playlistInfo: (item) => item });
  assert.equal(result.results[0].status, "failed");
  assert.match(result.results[0].message, /“Déjà vu” is not in your library\. Nothing was added/);
  assert.equal(calls.duplicate.length, 0);
});

test("one save puts an episode's library song into both playlists under its library ID", () => {
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "October 2026");
  const library = trackRecord({ ...RECORDING, id: "LIB" });
  const adapter = mockAdapter({ playlists: [favorites, month], libraryTrack: library });
  const result = executeRequest(addRequest({ track: { ...CHART_SONG } }), adapter);
  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.deepEqual([...favorites.tracks, ...month.tracks], ["LIB", "LIB"]);
  assert.deepEqual(result.track, CHART_SONG);
});

// A song the app has just added to the library through Apple Music.

const CATALOG_SONG = Object.freeze({ id: "catalog:4", name: "Déjà vu", artist: "Beyoncé", album: "B'Day (Deluxe)", duration: 240.9,
  source: "catalog" });

test("a song that is nowhere on the Mac is reported with its own code for every playlist, before any write", () => {
  const favorites = playlist("A", "Favorites");
  const { music } = chartMusic({}, [[]]);
  const adapter = mockAdapter({ playlists: [favorites] });
  adapter.prepareLibraryTrack = makeJXAAdapter(music).prepareLibraryTrack;
  const result = executeRequest(addRequest({ track: { ...CHART_SONG } }), adapter);
  assert.deepEqual(result.results.map((item) => [item.status, item.code]), [["failed", 9002], ["failed", 9002]]);
  assert.equal("inLibrary" in result, false);
  assert.equal(favorites.tracks.size, 0);
});

test("after Apple Music added a song the helper waits for its library copy and imports nothing itself", () => {
  const fake = chartMusic({ playing: STREAM_SONG });
  const rows = [];
  fake.libraryPlaylist.tracks.whose = ({ name }) => rows.filter((row) => row.name() === name);
  let waits = 0;
  const before = global.delay;
  global.delay = () => { waits += 1; if (waits === 3) rows.push(jxaTrack({ ...RECORDING, id: "NEW" })); };
  try {
    assert.equal(makeJXAAdapter(fake.music).prepareLibraryTrack(CATALOG_SONG).data.id, "NEW", "another spelling of the album is fine");
  } finally { global.delay = before; }
  assert.equal(waits, 3);
  assert.equal(fake.calls.duplicate.length, 0);
});

test("another length or artist never counts as the added song", () => {
  const prepare = (tracks, known = []) => {
    const { music } = chartMusic({ initialTracks: tracks.map((item) => jxaTrack(item)) });
    const realNow = Date.now, before = global.delay;
    let now = realNow();
    Date.now = () => now;
    global.delay = () => { now += 30000; };
    try { return makeJXAAdapter(music).prepareLibraryTrack({ ...CATALOG_SONG, known }); } finally { Date.now = realNow; global.delay = before; }
  };
  const notYet = /accepted “Déjà vu”, but it has not appeared.*Nothing was added to your playlists/;
  assert.throws(() => prepare([]), notYet);
  assert.throws(() => prepare([{ ...RECORDING, duration: 301 }]), notYet);
  assert.throws(() => prepare([{ ...RECORDING, artist: "Somebody Else" }]), notYet);
  assert.throws(() => prepare([RECORDING], [RECORDING.id]), (error) => error.code === 9003, "a version that was there before");
  assert.equal(prepare([{ ...RECORDING, id: "L2" }, { ...RECORDING, id: "L1" }]).data.id, "L1", "two new copies: always the same one");
});

test("an added song goes into both playlists under its library ID, and the answer says it is in the library", () => {
  const favorites = playlist("A", "Favorites"), month = playlist("M", "October 2026");
  const adapter = mockAdapter({ playlists: [favorites, month], libraryTrack: trackRecord({ ...RECORDING, id: "NEW" }) });
  const result = executeRequest(addRequest({ track: { ...CATALOG_SONG } }), adapter);
  assert.deepEqual(result.results.map((item) => item.status), ["added", "added"]);
  assert.equal(result.inLibrary, true);
  assert.deepEqual([...favorites.tracks, ...month.tracks], ["NEW", "NEW"]);
});

// The Christmas playlist: a third destination from 10 November to 31 December
// (11 December 2026). The app sends its name only in that time.
test("snapshot reports the Christmas playlist only when the app names it", () => {
  const playlists = () => [playlist("A", "Favorites"), playlist("M", "December 2026"),
    playlist("X", "Christmas 2026", { tracks: [STREAM_SONG.id] })];
  const without = executeRequest({ command: "snapshot", monthName: "December 2026" }, mockAdapter({ playlists: playlists() }));
  assert.equal("christmas" in without, false);

  const result = executeRequest({ command: "snapshot", monthName: "December 2026", christmasName: "Christmas 2026" },
    mockAdapter({ playlists: playlists() }));
  assert.deepEqual(result.christmas, { id: "X", name: "Christmas 2026", exists: true, contains: true });
  assert.equal(result.month.contains, false);

  const missing = executeRequest({ command: "snapshot", monthName: "December 2026", christmasName: "Christmas 2026" },
    mockAdapter({ playlists: playlists().slice(0, 2) }));
  assert.deepEqual(missing.christmas, { id: null, name: "Christmas 2026", exists: false, contains: false });
});

test("ensureChristmas creates the playlist once and reuses it afterwards", () => {
  const adapter = mockAdapter({ createdID: "NEW-XMAS" });
  const request = { command: "ensureChristmas", monthName: "November 2026", christmasName: "Christmas 2026" };
  assert.deepEqual(executeRequest(request, adapter), {
    ok: true, created: true, christmas: { id: "NEW-XMAS", name: "Christmas 2026", exists: true }
  });
  assert.deepEqual(executeRequest(request, adapter), {
    ok: true, created: false, christmas: { id: "NEW-XMAS", name: "Christmas 2026", exists: true }
  });
  assert.deepEqual(adapter.calls.create, ["Christmas 2026"]);
});

test("only a name of the form “Christmas <year>” is accepted", () => {
  for (const christmasName of ["Favorites", "Christmas", "Christmas 2026 ", "christmas 2026", 2026]) {
    const adapter = mockAdapter();
    for (const command of ["ensureChristmas", "snapshot"]) {
      const result = executeRequest({ command, monthName: "December 2026", christmasName }, adapter);
      assert.equal(result.ok, false, `${command} ${christmasName}`);
    }
    assert.deepEqual(adapter.calls.create, []);
  }
  assert.equal(executeRequest({ command: "ensureChristmas", monthName: "December 2026" }, mockAdapter()).ok, false);
});

test("add saves to the Christmas playlist and creates it when it is missing", () => {
  const favorites = playlist("A", "Favorites");
  const month = playlist("M", "December 2026");
  const adapter = mockAdapter({ playlists: [favorites, month], createdID: "NEW-XMAS", libraryData: LIBRARY_SONG });
  const result = executeRequest(addRequest({ monthName: "December 2026", christmasName: "Christmas 2026",
    targets: ["christmas"] }), adapter);

  assert.deepEqual(result.results, [{ target: "christmas", name: "Christmas 2026", status: "added" }]);
  assert.deepEqual(adapter.calls.create, ["Christmas 2026"]);
  assert.deepEqual(adapter.calls.order.slice(0, 2), ["prepare", "create"]);
  assert.equal(favorites.tracks.size + month.tracks.size, 0);

  const again = executeRequest(addRequest({ monthName: "December 2026", christmasName: "Christmas 2026",
    targets: ["favorites", "month", "christmas"] }), adapter);
  assert.deepEqual(again.results.map((item) => [item.target, item.status]),
    [["favorites", "added"], ["month", "added"], ["christmas", "alreadyPresent"]]);
  assert.deepEqual(adapter.calls.create, ["Christmas 2026"]);
});

test("the Christmas target is refused when the app names no Christmas playlist", () => {
  const adapter = mockAdapter({ playlists: [playlist("A", "Favorites"), playlist("X", "Christmas 2026")] });
  const result = executeRequest(addRequest({ targets: ["christmas"] }), adapter);
  assert.equal(result.ok, false);
  assert.match(result.error, /Unknown playlist target/);
  assert.deepEqual(adapter.calls.duplicate, []);
});

test("a Christmas playlist that cannot be created fails alone", () => {
  const adapter = mockAdapter({ playlists: [playlist("A", "Favorites"), playlist("M", "December 2026")],
    createError: new Error("Music refused"), libraryData: LIBRARY_SONG });
  const result = executeRequest(addRequest({ monthName: "December 2026", christmasName: "Christmas 2026",
    targets: ["favorites", "christmas"] }), adapter);
  assert.deepEqual(result.results.map((item) => [item.target, item.name, item.status]),
    [["favorites", "Favorites", "added"], ["christmas", "Christmas 2026", "failed"]]);
});

// The favorites playlist is whichever playlist the app names.
test("the favorites playlist is found by the name the app sends", () => {
  const playlists = () => [playlist("F", "Favorites"), playlist("K", "Keepers", { tracks: [STREAM_SONG.id] }),
    playlist("M", "October 2026")];
  const named = executeRequest({ command: "snapshot", monthName: "October 2026", favoritesName: "Keepers" },
    mockAdapter({ playlists: playlists() }));
  assert.deepEqual(named.favorites, { id: "K", name: "Keepers", exists: true, contains: true });
  const byDefault = executeRequest({ command: "snapshot", monthName: "October 2026" }, mockAdapter({ playlists: playlists() }));
  assert.equal(byDefault.favorites.id, "F");

  const adapter = mockAdapter({ playlists: playlists(), libraryData: LIBRARY_SONG });
  const saved = executeRequest(addRequest({ favoritesName: "Keepers", targets: ["favorites"] }), adapter);
  assert.deepEqual(saved.results, [{ target: "favorites", name: "Keepers", status: "added" }]);
  assert.equal(adapter.playlists[0].tracks.size, 0);
});

test("a missing favorites playlist is never created and says what to do", () => {
  const adapter = mockAdapter({ playlists: [playlist("M", "October 2026")] });
  const result = executeRequest(addRequest({ favoritesName: "Keepers" }), adapter);
  assert.equal(result.ok, false);
  assert.match(result.error, /No playlist named “Keepers” exists\. Create it in Music/);
  assert.deepEqual(adapter.calls.create, []);
  assert.deepEqual(adapter.calls.duplicate, []);
  for (const favoritesName of ["", "   ", 7, {}]) {
    assert.equal(executeRequest({ command: "snapshot", monthName: "October 2026", favoritesName }, mockAdapter()).ok, false);
  }
});
