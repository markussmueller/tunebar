# Contributing

Thanks for looking. TuneBar is a small personal tool, so the bar for new features is "would most people who keep monthly playlists want this".

- **Bugs:** open an issue with your macOS and Music versions, what you clicked, and the lines from `log show --last 10m --predicate 'subsystem == "io.github.markussmueller.TuneBar"'`. Remove song titles if you'd rather not share them.
- **Ideas:** open an issue before writing code, so nobody builds something that won't be merged.
- **Pull requests:** keep them small and on one subject. Run both test suites and `./build.sh` first; CI runs the same three.

Two rules the code holds itself to:

1. Everything that touches Music goes through `Resources/MusicBridge.js` and gets a test with the fake Music in `Tests/music-bridge.test.cjs`. A bug found live gets a test that fails without the fix.
2. TuneBar never guesses. Two playlists with the same name, or several versions of a song, stop the save and say why.
