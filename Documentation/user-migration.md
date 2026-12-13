# Moving to Notchako with companion apps

This page is for people who already use Notchako. It explains what changes when
you update, what moved into separate companion apps, what happens to your
settings, and how to go back if you need to.

The short version:

- Notchako keeps working on its own. Companion apps are optional.
- Nothing is downloaded, installed or turned on for you.
- Turning a companion on never opens the camera, starts audio capture or shows a
  permission prompt by itself.
- Your Notchako settings are kept.

## What changes in each edition

| Edition | What changes |
| --- | --- |
| Mac App Store | Nothing in this version. The app keeps its built-in live music bars and shows what plays in Apple Music and Spotify, as before. It has no Extensions page and does not work with companion apps. |
| Notchako built from source (GitHub, `scripts/bundle.sh`) | Nothing. It keeps its built-in live music bars and its built-in helper that shows what plays in any app. It has no Extensions page. |
| Notchako Direct (downloaded outside the Mac App Store) | Several features now come from companion apps. See below. |

### Notchako Direct in detail

| Feature | Before | Now |
| --- | --- | --- |
| Music bars that follow the beat | Built in (Notchako Direct listened to system audio) | From the **Browser Live Audio** companion. Without it, the bars still move, using Notchako's gentle built-in animation, even when "Live audio" is chosen. |
| What is playing in any app, browsers included | Built in (a bundled helper) | From **Browser Live Audio**. |
| What is playing in Apple Music and Spotify | Through the bundled helper | Through Apple Events, like the App Store edition, whenever Browser Live Audio is not connected. The first time Notchako Direct reads Music or Spotify this way, macOS may ask: "Notchako Direct wants to control Music" (or Spotify). Allow it to see those apps in the notch. You can change this later in System Settings > Privacy & Security > Automation. |
| NotchWho (experimental face check) | Inside Notchako Direct, with its own settings tab | A separate app, **NotchWho**. The NotchWho tab in Notchako's settings is replaced by **Extensions**. |
| System audio recording permission | Asked by Notchako Direct | Notchako Direct no longer asks for it. Browser Live Audio asks for it in its own name, only after you allow it in its window. |
| Camera permission | Used for the mirror and NotchWho | Notchako Direct uses the camera only for the mirror. NotchWho asks for the camera in its own name. |

Notchako Direct tells you where the bars come from: Settings > Music shows
"Live audio bars and browser music come from the Browser Live Audio extension"
with a button that opens the Extensions page.

## What moved into companion apps

| Companion | What it does | Works with | Asks for |
| --- | --- | --- | --- |
| Browser Live Audio | Shows what plays in any app, browsers included, and makes the bars follow the beat | Notchako Direct | System audio recording, after you click **Allow Audio Capture** in its window |
| NotchWho (experimental) | On-device face check, shown as a mascot in the notch | Notchako Direct only | Camera, the first time you set up a profile, check the camera or click Notchako's permission button for it |

Each companion is its own app. Installing one installs nothing else, and
removing one does not affect the other. Notchako keeps working with none, one
or both.

NotchWho ships without face models. Until you install licensed models yourself,
it cannot set up or test a face profile. It never unlocks your Mac and is not
Face ID.

## Install a companion

1. Download the companion's disk image (for example
   `BrowserLiveAudio-v1.0.0.dmg`) and its `.sha256` file. Download only the ones
   you want.
2. Optional: check the download in Terminal, in the download folder:
   `shasum -a 256 -c BrowserLiveAudio-v1.0.0.dmg.sha256` prints `OK`.
3. Open the disk image and drag the app into **Applications**.
4. In Notchako Direct, open **Settings > Extensions**. The companion shows as
   **Installed**.

More detail: [installation.md](installation.md),
[Browser Live Audio](../Extensions/BrowserLiveAudio/README.md),
[NotchWho](../Extensions/NotchWho/README.md).

## Turn a companion on

In **Settings > Extensions**, turn the switch on. This only lets Notchako talk to
that app.

- **Browser Live Audio:** Notchako starts it in the background when it wants
  music information, without a window. To get bars that follow the beat, click
  **Allow Audio…** next to Browser Live Audio on the Extensions page (or open
  Browser Live Audio from Applications) and click **Allow Audio Capture**. The
  first time the bars start after that, macOS asks whether Browser Live Audio
  may record system audio.
- **NotchWho:** turning it on starts nothing. NotchWho's card on the
  Extensions page has the buttons you need:
  - **Allow Camera…** appears while NotchWho has not asked for the camera yet;
    clicking it lets NotchWho ask macOS for the camera.
  - **Set Up…** (or **Open NotchWho…** once a profile exists) opens NotchWho's
    own window, where you set up a face profile.
  - **Test** runs a face check and shows the mascot in the notch; **Stop** ends
    it.

  A check started from NotchWho's own window, when you opened NotchWho from
  Applications yourself, is not shown in Notchako's notch. Use **Test** to see
  it there.

A switch that is new to you starts off. Notchako never turns a companion on by
itself, even when it finds one installed.

## Turn a companion off

In **Settings > Extensions**, turn the switch off. Notchako tells the companion
to stop, and it quits right away unless its own window is open. Nothing of it
keeps running for Notchako. Notchako also says goodbye to every companion when
Notchako itself quits.

## Remove a companion

1. Turn it off in **Settings > Extensions**.
2. If its window is open, quit it.
3. Drag the app from **Applications** to the Bin.

Notchako then shows it as **Not installed**. To also remove what the companion
kept on your Mac:

| Companion | What it keeps | How to remove it |
| --- | --- | --- |
| Browser Live Audio | Its settings (your consent, the menu bar icon choice) | `defaults delete dev.fnsh.notchako.audio` in Terminal; remove it from System Settings > Privacy & Security > Screen & System Audio Recording |
| NotchWho | Encrypted face profile and any models in `~/Library/Application Support/NotchWho/`, a Keychain item `dev.fnsh.notchwho.vault.v1`, its settings | Delete the profile in NotchWho's window before removing the app, or: delete the folder, run `security delete-generic-password -s dev.fnsh.notchwho.vault.v1` and `defaults delete dev.fnsh.notchwho`, and run `tccutil reset Camera dev.fnsh.notchwho` |

## What happens to your settings

### Notchako's own settings

Every Notchako setting is kept, with the same name and in the same place as
before: notch size and motion, sounds, haptics, mirror, alerts, layouts,
widgets, shelf, and the music settings ("Show now playing", music activity,
tint from artwork, source icon, and the "Live audio" / "Animated" bar choice).
Notchako Direct keeps using its own settings, separate from the App Store
edition.

New in Notchako Direct: one setting per companion records whether you turned it
on (`extensions.preference.dev.fnsh.notchako.audio` and
`extensions.preference.dev.fnsh.notchwho`). Until you use a switch, there is no
such setting and the companion counts as off.

If "Live audio" was chosen for the bars, it stays chosen. In Notchako Direct it
takes effect once Browser Live Audio is installed, on and allowed to capture
audio; until then the bars use the animation.

### NotchWho settings and data from an earlier Notchako Direct

If you used NotchWho inside an earlier Notchako Direct, none of its settings or
data is carried over to the NotchWho app. This is deliberate: a companion never
reads what Notchako stored.

| What the earlier Notchako Direct kept | Read by the new Notchako Direct | Read by NotchWho |
| --- | --- | --- |
| `notchWho.enabled`, `notchWho.performanceMode`, `notchWho.verifyOnWake` in Notchako Direct's settings (`dev.fnsh.notchako.direct`) | No | No. NotchWho keeps the same three settings in its own domain (`dev.fnsh.notchwho`), starting with NotchWho off. |
| Encrypted face profile, `~/Library/Application Support/Notchako Direct/NotchWho/profile.sealed` | No | No |
| Keychain item `dev.fnsh.notchako.direct.notchwho.vault.v1` (the key for that profile) | No | No |
| Keychain item `dev.fnsh.notchako.direct.notchwho.template.v1` (an older template item) | No | No |
| Models in `~/Library/Application Support/Notchako Direct/NotchWho/Models/` | No | No |

What to do:

1. In NotchWho's window, turn NotchWho on again (macOS asks you to confirm it is
   you) and set up a new face profile.
2. If you installed models before, move them from
   `~/Library/Application Support/Notchako Direct/NotchWho/Models/` to
   `~/Library/Application Support/NotchWho/Models/`, then open NotchWho's window
   so it reads them again.
3. Unless you plan to go back to the earlier Notchako Direct (see below), remove
   the old data, which nothing reads any more:

   ```sh
   rm -rf ~/Library/Application\ Support/Notchako\ Direct/NotchWho
   security delete-generic-password -s dev.fnsh.notchako.direct.notchwho.vault.v1
   security delete-generic-password -s dev.fnsh.notchako.direct.notchwho.template.v1
   defaults delete dev.fnsh.notchako.direct notchWho.enabled
   defaults delete dev.fnsh.notchako.direct notchWho.performanceMode
   defaults delete dev.fnsh.notchako.direct notchWho.verifyOnWake
   ```

   Remove only the `NotchWho` folder: the rest of
   `~/Library/Application Support/Notchako Direct/` belongs to Notchako Direct
   itself. A `security` line that prints "could not be found" means that item
   was never created.

### Permissions

Permissions are not moved between apps. Each companion asks for its own, in its
own name, only after you click something that needs it. The system audio
permission you may have given to the earlier Notchako Direct is no longer used
by Notchako Direct; you can remove it from System Settings > Privacy & Security >
Screen & System Audio Recording.

## When a companion is missing or stops

- Notchako works as before without it. The Extensions page shows **Not
  installed** and explains that extensions are separate apps.
- If a companion quits, crashes or is removed while in use, Notchako removes what
  it was showing, restores the notch and shows **Disconnected** or **Not
  installed**. Without Browser Live Audio, Notchako Direct goes back to Apple
  Music and Spotify on its own.
- Companions do not keep running in the background: each quits about 20 seconds
  after nothing needs it, and at once when you turn it off or Notchako quits
  (unless its own window is open).

## Going back to the previous version

The App Store edition and the version built from source did not change, so there
is nothing to undo for them.

For Notchako Direct:

1. Turn every companion off in **Settings > Extensions**, then quit Notchako
   Direct.
2. Replace **Notchako Direct** in Applications with the earlier version you
   downloaded before.
3. Open it. Your Notchako settings are where it expects them. The earlier version
   ignores the `extensions.preference.*` settings.
4. The earlier version shows music from any app and live bars itself again.
   macOS may ask again whether Notchako Direct may record system audio.
5. Its built-in NotchWho reads its old profile, Keychain item and models again,
   as long as you did not remove them (step 3 of "What to do" above).
6. The earlier version does not know the companion apps and never starts them.
   You can leave them installed or remove them as described above.
