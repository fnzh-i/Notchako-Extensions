# Browser Live Audio

Music from any app, browsers included, with bars that follow the beat.

Browser Live Audio is a companion app for Notchako. It does the listening and
the analysis; Notchako draws the bars and the track in the notch. Installing it
installs nothing else, and Notchako works the same without it.

## What it does

- **Live levels.** While Notchako asks for them, it listens to what the Mac
  plays through a Core Audio process tap and turns the sound into a few levels
  (four by default: bass, low-mids, mids, highs). Notchako gets one byte per band
  and a flag that says whether anything is audible, at most 60 times a second
  (15 in Low Power Mode, 10 when the Mac is hot).
- **Now playing.** It follows what plays in any app, browsers included, through
  the vendored MediaRemote adapter (see `THIRD_PARTY_NOTICES.md`), and passes on
  the title, artist, album, position, the app that plays, and small artwork. It
  also forwards the notch's playback controls (play/pause, next, previous, seek,
  shuffle, repeat).
  Only the Direct edition of Notchako asks for this. The App Store edition asks
  for live levels only, and Browser Live Audio never starts the adapter for it,
  even if asked.
- **Before the adapter runs.** The adapter is a small perl script and framework
  run by `/usr/bin/perl`. Before each start Browser Live Audio checks its own
  signature, nested code and resources included, and refuses to start the
  helper if anything in the app changed; the Extensions page then shows an
  error. The helper gets a fixed environment (`PATH=/usr/bin:/bin` only), so
  nothing such as `PERL5LIB`, `PERL5OPT` or `DYLD_*` is passed on to it. Debug
  builds without a bundle signature skip the check and log that once; release
  builds only use the adapter inside the app.

## What it captures, and what it never keeps

- Audio is analysed in memory, one 1024-sample window at a time, and thrown
  away. Nothing is recorded, written to disk or sent anywhere. Only band levels
  leave the app.
- The audio tap exists only while capture is on. Stopping releases the tap, the
  private aggregate device and the IO proc at once.
- Capture never starts by itself. It needs both your consent, given with the
  **Allow Audio Capture** button in this app's own window, and a request from
  Notchako while its live bars are on. Launching the app or connecting to
  Notchako never starts it.
- While capture runs, a waveform icon shows in the menu bar (you can hide it in
  the app's window).
- Track titles and artwork are passed to Notchako and are not stored. Logs never
  contain audio or track titles.

## Install

You need macOS 15 or later and a Notchako build with the Extensions page (the
Direct edition).

1. Get the disk image, `BrowserLiveAudio-v<version>.dmg`, and its `.sha256` file
   from the extension's release page. The address of that page is announced
   when this repository is published; there is no download yet.
2. Optional: check the download in Terminal, in the folder you saved it to:
   `shasum -a 256 -c BrowserLiveAudio-v<version>.dmg.sha256` prints `OK`.
3. Open the disk image and drag **Browser Live Audio** into **Applications**.
   Run it from there, not from the disk image.
4. Open Notchako, then **Settings**, then **Extensions**. Browser Live Audio
   shows as **Installed**. Turn it on. This only lets Notchako talk to it; no
   permission request appears and nothing is captured yet.
5. Notchako can now show what plays in any app. For bars that follow the beat,
   open Browser Live Audio's window (from the Extensions page, or by opening the
   app from Applications) and click **Allow Audio Capture**.
6. The first time the bars start after that, macOS asks whether Browser Live
   Audio may record system audio. Allow it. If you deny it, the Extensions page
   shows **Permission required**; you can change your mind later in System
   Settings > Privacy & Security > Screen & System Audio Recording (the window
   has a button that opens it).

You never need to keep the app open. Notchako starts it in the background when
it needs it, and it quits by itself about 20 seconds after nothing needs it.

## Remove

1. In Notchako's Extensions page, turn Browser Live Audio off. It quits.
2. Drag **Browser Live Audio** from **Applications** to the Bin.
3. To also remove its settings (your consent and the menu bar icon choice), run
   in Terminal: `defaults delete dev.fnsh.notchako.audio`
4. To remove the system audio permission entry, open System Settings > Privacy &
   Security > Screen & System Audio Recording, select Browser Live Audio and
   remove it with the minus button.

The app keeps nothing else: no recordings, no files in Application Support, no
Keychain items. Removing it does not affect Notchako or any other extension.
Without it, Notchako still shows what plays in Apple Music and Spotify.

## How it talks to Notchako

- The two apps talk over a private local connection (a Unix socket in a folder
  only your user account can open). Nothing goes over the network.
- Before either side reads anything, each checks that the other one is the real
  app: signed by the same developer and with the expected identifier. Anything
  else is turned away.
- Notchako asks; Browser Live Audio answers. Notchako says when it wants live
  levels and how many bars, whether it wants to know what plays, and which
  playback button you pressed. Browser Live Audio sends back the bar heights (a
  few bytes each time), whether anything is audible, the track details, small
  artwork, and its own status for the Extensions page.
- When Notchako quits, turns the extension off, or goes away for any reason,
  capture and the now-playing helper stop at once.
- If you quit Browser Live Audio yourself while Notchako uses it, it tells
  Notchako, which then does not start it again on its own.

## Layout

| Folder | What is in it |
|---|---|
| `Capture/` | The audio tap: start, stop, permission and failure reporting (`AudioLevelMonitor`). Core Audio sits behind `AudioHardwareAccess`, so tests and the debug-only `SyntheticAudioHardware` run the same analysis without a tap. |
| `Processing/` | FFT, band levels, smoothing, rate limiting and quantising. |
| `BrowserIntegration/` | The MediaRemote adapter process, stream parsing, artwork, playback commands and which app is playing (`NowPlayingMonitor`). |
| `Service/` | `LiveAudioService`: the connection to Notchako and its rules (consent, power limits, sleep, when to quit). No windows. |
| `App/` | The app: launch modes, the settings window, the menu bar indicator. |
| `Resources/` | `Info.plist` and `BrowserLiveAudio.entitlements` for the app bundle. |
| `Vendor/mediaremote-adapter/` | The adapter, unchanged from upstream. |
| `Scripts/build-adapter.sh` | Builds `MediaRemoteAdapter.framework` from the vendored sources. |
| `Scripts/bundle-extras.sh` | Puts the adapter framework, its script and its licence into an assembled app. |
| `Tests/BrowserLiveAudioEngineTests/` | Engine tests. They never create a real audio tap or start the real adapter. |
| `Tests/BrowserLiveAudioServiceTests/` | Service tests, with stand-ins for the tap, the adapter, power and time. |

## Build and test

From this folder:

```sh
swift build
swift test
```

The tests feed synthetic sound through the real FFT path, use fake processes
for the adapter and fake monitors for the service, so they need no permission
and show nothing on screen.

The app bundle is built from the repository root with
`Distribution/build-extension.sh BrowserLiveAudio` (see
`../../Documentation/development.md`). It runs `Scripts/bundle-extras.sh`, which
builds the adapter framework in a temporary folder and puts it in
`Contents/Frameworks/MediaRemoteAdapter.framework`, with the script in
`Contents/Resources/mediaremote-adapter.pl`; that is where
`AdapterResources.locate()` looks.

To build only the adapter framework (needs the Xcode command line tools):

```sh
Scripts/build-adapter.sh <output-directory>
```

### Debug builds only

- `BROWSERLIVEAUDIO_SYNTHETIC=1` replaces the audio tap with made-up sound and
  the adapter with one made-up track. Nothing is captured, so there is no
  consent step and no menu bar icon. It is for checking the whole path to
  Notchako without permissions.
- `BROWSERLIVEAUDIO_MANIFEST=<path to manifest.json>` lets the bare executable
  run outside an app bundle.

Neither exists in a release build.
