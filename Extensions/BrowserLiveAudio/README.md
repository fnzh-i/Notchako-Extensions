# Browser Live Audio

Music from any app, browsers included, with bars that follow the beat.

Browser Live Audio is a companion app for Notchako. It does the listening and
the analysis; Notchako draws the bars and the track in the notch. Installing it
installs nothing else, and Notchako works the same without it.

## What it does

- **Live levels.** While Notchako asks for them, it listens to what the Mac
  plays through a Core Audio process tap and turns the sound into a few levels
  (four by default: bass, low-mids, mids, highs). Notchako gets one byte per band
  and a flag that says whether anything is audible, at most 60 times a second.
- **Now playing.** It follows what plays in any app, browsers included, through
  the vendored MediaRemote adapter (see `THIRD_PARTY_NOTICES.md`), and passes on
  the title, artist, album, position, the app that plays, and small artwork. It
  also forwards the notch's playback controls (play/pause, next, previous, seek,
  shuffle, repeat).

## What it captures, and what it never keeps

- Audio is analysed in memory, one 1024-sample window at a time, and thrown
  away. Nothing is recorded, written to disk or sent anywhere. Only band levels
  leave the app.
- The audio tap exists only while capture is on. Stopping releases the tap, the
  private aggregate device and the IO proc at once.
- Capture never starts by itself: only on Notchako's request, after the user
  turned it on.
- Track titles and artwork are passed to Notchako and are not stored. Logs never
  contain audio or track titles.

## Layout

| Folder | What is in it |
|---|---|
| `Capture/` | The audio tap: start, stop, permission and failure reporting (`AudioLevelMonitor`). Core Audio sits behind `AudioHardwareAccess`, so tests and the debug-only `SyntheticAudioHardware` run the same analysis without a tap. |
| `Processing/` | FFT, band levels, smoothing, rate limiting and quantising. |
| `BrowserIntegration/` | The MediaRemote adapter process, stream parsing, artwork, playback commands and which app is playing (`NowPlayingMonitor`). |
| `Vendor/mediaremote-adapter/` | The adapter, unchanged from upstream. |
| `Scripts/build-adapter.sh` | Builds `MediaRemoteAdapter.framework` from the vendored sources. |
| `Tests/BrowserLiveAudioEngineTests/` | Unit tests. They never create a real audio tap or start the real adapter. |

The app and its connection to Notchako are added to this package as their own
targets.

## Build and test

From this folder:

```sh
swift build
swift test
```

The tests feed synthetic sound through the real FFT path and use fake processes
for the adapter, so they need no permission and show nothing on screen.

To build the adapter framework (needs the Xcode command line tools):

```sh
Scripts/build-adapter.sh <output-directory>
```

It writes `<output-directory>/MediaRemoteAdapter.framework`, signed ad hoc. The
app bundle carries the script in `Contents/Resources/mediaremote-adapter.pl` and
the framework in `Contents/Frameworks/MediaRemoteAdapter.framework`; that is
where `AdapterResources.locate()` looks.

## Install

To be written with the companion app.

## Remove

To be written with the companion app.
