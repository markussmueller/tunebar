# Changelog

All notable changes to TuneBar. The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [0.6.0] - 2026-12-11

### Added
- The favorites playlist can be any playlist: type its name in Options.
- The Christmas playlist is an option.
- `TUNEBAR_APP_NAME` and `TUNEBAR_BUNDLE_ID` build settings, and an optional `build.env`.

### Changed
- Song lists for podcast episodes are read from a folder you name in the `episodeSongsFolder` setting, for any episode. Without it TuneBar never looks at Podcasts.
- The log uses the app's own bundle identifier as its subsystem.
- Buttons and headings use sentence case.

## [0.5.0] - 2026-12-11

### Added
- A third destination, "Christmas" with the year, from 10 November to 31 December. It is created like the monthly playlist.

## [0.4.2] - 2026-12-07

### Added
- `--check-apple-music` asks Apple Music for one public song and logs the answer, without adding anything.
- "Open song in Music" after a save that needed Apple Music and failed.

### Changed
- Clearer wording when Apple does not know the app's bundle identifier yet.

## [0.4.1] - 2026-12-07

### Fixed
- An episode's song with several versions in the library is settled by album and length, by Apple Music, or by a choice in the menu, where 0.4.0 stopped with an error.

## [0.4.0] - 2026-12-07

### Added
- An episode's song that is not in the library is added through the Apple Music API, then saved to the playlists.

## [0.3.0] - 2026-12-07

### Added
- Songs inside podcast episodes: with a song list for the episode, the menu shows the song at the current position in Apple Podcasts and saves it.

## [0.2.4] - 2026-12-01

### Fixed
- The monthly playlist could not be created on Music 1.7.2 ("Can't convert types", error -1700). It is now made with Music's own `make` command.

## [0.2.3] - 2026-11-16

### Fixed
- Songs with accented letters were refused as "the current song changed": the accent was rewritten on the way to the helper. The request now travels as plain ASCII.
- The song that is saved is the one that was clicked, by its ID, whatever Music plays by then.
- The menu bar icon returns to the note after a save confirmation and stays clickable.

## [0.2.2] - 2026-11-16

### Fixed
- "Message not understood" when saving a song from an Apple Music playlist saved in the library.

### Changed
- Error messages say what to do, and every save and read failure is logged.

## [0.2.1] - 2026-11-15

### Added
- Songs on live radio that are not in the library are added to it and saved in one click.

## [0.2.0] - 2026-10-20

### Changed
- New design for macOS 26 (Liquid Glass): cover art, one row per playlist, Options on their own page.

## [0.1.4] - 2026-10-09

### Changed
- The menu closes as soon as a save is accepted.

## [0.1.3] - 2026-10-09

### Added
- Completion toast.

### Changed
- The menu opens from cached data; reads and saves are queued and never block each other.

## [0.1.2] - 2026-10-09

### Fixed
- A slow import into the library no longer fails after 15 seconds; the save waits up to 90.

## [0.1.0] - 2026-10-09

### Added
- Save the playing song to a favorites playlist, the monthly playlist, or both. Automatic monthly playlists.
