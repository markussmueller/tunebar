# TuneBar

A macOS menu bar app that saves the song playing in Apple Music to your favorites playlist, to this month's playlist, or to both, with one click.

<img src="docs/menu.png" width="392" alt="The TuneBar menu: the playing song, an “Add to both playlists” button, and one row each for December 2026, Favorites and Christmas 2026">

I keep one playlist per month ("December 2026") next to one long list of favorites. Adding a song to both in Music takes several clicks and a look at the screen. TuneBar makes it one click or ⌘B, creates the month's playlist when a new month starts, and tells you when the song is already there.

## What it does

- **Saves the playing song** to your favorites playlist, the current month's playlist, or both. A row shows a filled circle when the song is already in that playlist.
- **Creates the monthly playlist** by itself ("January 2027", English month names, your Mac's time zone). It reuses a playlist with exactly that name and never fills in months you skipped.
- **Handles songs that are not in your library yet.** A streaming song, a song from an Apple Music playlist or a song on a live radio station is added to your library first, then to the playlists.
- **Keeps working when the song changes.** The song you clicked is the song that is saved, also when Music has moved on by the time the save runs.
- **Christmas playlist, if you want it.** From 10 November to 31 December a third row saves to "Christmas" with the year. Off by default.
- **Confirms quietly.** The menu closes at once, the save runs in the background, and a small toast and the menu bar icon show the result.

## Requirements

- macOS 26 or later on Apple silicon
- The Music app, with a playlist for your favorites. An Apple Music subscription is only needed for songs you stream and have not added yet.
- The Automation permission for Music, which macOS asks for the first time you connect. It is how TuneBar reads the current song and adds it to a playlist.
- To build: Xcode or its command line tools with Swift 6.2 and the macOS 26 SDK

There is no download yet; you build it yourself, which takes about a minute. The app is not notarised by Apple. Because you build it on your own Mac, macOS opens it without a warning.

## Install

```sh
git clone https://github.com/markussmueller/tunebar.git
cd tunebar
./build.sh --install
open ~/Applications/TuneBar.app
```

`build.sh` signs with the first "Apple Development" certificate in your keychain; the free one Xcode creates for any Apple ID is enough. Without a certificate it signs ad hoc, which works, but macOS then asks for the Music permission again after every rebuild.

## Use

1. Play a song in Music and click the TuneBar icon in the menu bar.
2. Choose **Connect Apple Music** and allow the Automation prompt. TuneBar can now read the current song and add songs to playlists.
3. Open **Options** and type the name of your favorites playlist, if it is not called "Favorites". The playlist has to exist in Music; TuneBar never creates this one.
4. Click **Add to both playlists** (⌘B) or one of the rows.

Options also has: the Christmas playlist, creating the monthly playlist automatically, the toast, and launch at login.

## Privacy

- TuneBar talks to the Music app on your Mac through Apple Events (the Automation permission). It reads the current song, its cover and whether your playlists contain it, and it writes only what you click: songs into playlists, and the monthly playlist.
- It has no server, no account, no analytics and no update check. It makes no network requests of its own.
- The one exception is optional and described below: adding a song through the Apple Music API sends that song's catalogue ID to Apple.
- Song titles appear in the macOS log on your Mac (`log show --predicate 'subsystem == "io.github.markussmueller.TuneBar"'`), so a failed save can be traced. Nothing leaves the Mac.

## Limits

- Month names are English and the calendar is Gregorian.
- The favorites playlist must be a normal playlist: no Smart Playlist, no folder. Two playlists with the same name stop TuneBar until one is renamed; it never guesses.
- TuneBar and Music both have to be running for the monthly playlist to be created. It does not launch Music.
- If you use it on two Macs with a synced library, let only one of them create the monthly playlist (Options → Create automatically), or both may create it before the sync arrives.
- A radio song can be added only while it still plays: Music has no handle on it afterwards.

## Optional: songs inside podcast episodes

This is a niche feature and off unless you set it up. If you listen to music shows in Apple Podcasts and have a song list for an episode, TuneBar shows the song at the current position and saves it like any other.

```sh
defaults write io.github.markussmueller.TuneBar episodeSongsFolder "~/Music/episode-songs"
```

The folder holds one file per episode, named after the episode's ID in Podcasts, for example `my-show-2026-12-03.json`:

```json
{ "songs": [ { "start": 210, "title": "Paper Lanterns", "artist": "The Harbour Lights", "link": "https://music.apple.com/…?i=123456789" } ] }
```

`start` is seconds into the episode; `link` is optional. Two things to know:

- Reading what Podcasts plays uses a private macOS interface (MediaRemote). It may stop working with any macOS update; TuneBar then carries on without it.
- A song that is in your library or in an Apple Music playlist you saved needs nothing else. A song that is in neither is added through the Apple Music API, and Apple only answers apps whose bundle identifier is registered with the MusicKit service, which needs a paid Apple Developer account. Build with your own identifier (below) and register it, or live without this last part: TuneBar says so and offers to open the song in Music.

## Build settings

Put these in a file named `build.env` next to `build.sh` (it is ignored by git), or pass them in the environment:

| Setting | Default | What it does |
| --- | --- | --- |
| `TUNEBAR_APP_NAME` | `TuneBar` | Name of the installed app |
| `TUNEBAR_BUNDLE_ID` | `io.github.markussmueller.TuneBar` | Bundle identifier. macOS ties the Music permission and the settings to it, so keep the one you started with |
| `TUNEBAR_SIGN_IDENTITY` | first "Apple Development" certificate | Signing identity |
| `TUNEBAR_PROVISIONING_PROFILE` | none | Embeds a provisioning profile, if you ever need one |

## Development

```sh
node --test Tests/music-bridge.test.cjs                 # the Music helper, with a fake Music
swift test --scratch-path /private/tmp/tunebar-tests    # the app's model, with a fake helper
./build.sh                                              # the app, as dist/TuneBar.zip
```

How it is put together:

- `Resources/MusicBridge.js` is the only code that talks to Music. It runs in a short-lived `osascript` process per request, takes one JSON argument and returns one JSON answer, so its rules can be tested without Music.
- `Sources/TuneBarModel.swift` coordinates reads and saves: reads never block a click, saves never overlap, and a result is shown until you have seen it.
- `Sources/TuneBarMenu.swift` and `OptionsPage.swift` are the SwiftUI menu.
- `Tools/TuneBarProbe` drives the real save path from the command line for live checks. It saves for real.
- `TuneBar.app/Contents/MacOS/TuneBar --demo` shows a made-up song and never talks to Music; add `--screenshot` to open the menu for a few seconds. The picture above was taken that way.

TuneBar uses only Apple's frameworks and has no third-party code or assets. The icons are SF Symbols, drawn by macOS at run time.

See [CONTRIBUTING.md](CONTRIBUTING.md) and the [changelog](CHANGELOG.md).

## Problems

Open an issue on GitHub with your macOS and Music versions, what you clicked and what TuneBar showed. The log helps most:

```sh
log show --last 10m --predicate 'subsystem == "io.github.markussmueller.TuneBar"'
```

It contains song titles; remove them if you'd rather not share them.

## License

[MIT](LICENSE)
