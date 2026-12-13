# Installing extensions

Notchako works on its own. Extensions are optional apps that each add one
feature. Install only the ones you want: each one is downloaded, installed,
updated and removed on its own, and none of them needs another.

| Extension | Adds | Asks for |
| --- | --- | --- |
| NotchWho (experimental) | An on-device face check with a mascot in the notch | Camera |
| Browser Live Audio | Music from any app, browsers included, and bars that follow the beat | System audio recording |

## Which Notchako

Extensions work with **Notchako Direct**, the edition downloaded outside the Mac
App Store. The Mac App Store edition does not list extensions yet.

You need macOS 15 or later. Each release's notes say which Notchako version it
needs.

## Install one extension

1. Download the extension's disk image, for example `BrowserLiveAudio-v1.0.0.dmg`,
   and its `.sha256` file from the extension's release page. Download only the
   extensions you want.
2. Optional but recommended: check the download (see
   [Checking a download](#checking-a-download)).
3. Open the disk image and drag the app into **Applications**.
4. Open Notchako's settings and choose **Extensions**. The extension now shows
   as **Installed**.
5. Turn it on. Notchako may now talk to it. Turning it on never opens the camera,
   starts audio capture or shows a permission prompt by itself.

Keep the app in **Applications**. Notchako finds a companion by its identifier,
so it also finds it elsewhere, but Applications is where updates and removal
instructions expect it. Do not run it from the disk image.

You never need to open the companion yourself. Notchako starts it in the
background when it needs it, and it quits on its own when it is no longer
needed. If you open it from Finder, it shows its own settings window.

## Permissions

Each companion asks for its permission in its own name, and only after you
click something that needs it.

| Extension | Permission | When it is asked | Where to change it later |
| --- | --- | --- | --- |
| NotchWho | Camera | When you click **Allow Camera…** on its card in the Extensions page, or the first time you set up a face check in NotchWho's window | System Settings > Privacy & Security > Camera |
| Browser Live Audio | System audio recording | The first time live bars start after you clicked **Allow Audio Capture** in its window (the card's **Allow Audio…** button opens it) | System Settings > Privacy & Security > Screen & System Audio Recording |

What stays on your Mac:

- **NotchWho** sends Notchako only the phase of a check (searching, verifying,
  recognised and so on). Camera images, face data and keys never leave NotchWho.
  No model ships with it: until you install licensed models yourself, it
  recognises nobody. It never unlocks your Mac and is not Face ID. See
  `Extensions/NotchWho/README.md`.
- **Browser Live Audio** turns sound into a few bar heights on your Mac and sends
  those, plus the title, artist and artwork of what is playing. Nothing is
  recorded or saved.

If you deny a permission, the extension shows **Permission required** on the
Extensions page; the rest of Notchako keeps working.

## What Notchako does when an extension is missing

- The Extensions page shows it as **Not installed** and explains how to install it.
- Nothing is downloaded or installed for you.
- Everything else in Notchako works as before. Without Browser Live Audio,
  Notchako still shows what is playing in Apple Music and Spotify; other apps,
  browsers and bars that follow the beat need the extension.
- If an extension quits or is removed while it is in use, Notchako removes what
  it was showing, restores the notch and shows **Disconnected** or
  **Not installed**.
- An extension that is too old shows **Update required**; one that needs a newer
  Notchako shows **Incompatible**.

## Update an extension

1. Download the new disk image and check it.
2. In Notchako's Extensions page, turn the extension off. This also makes it quit.
3. Drag the new app into **Applications** and choose **Replace**.
4. Turn it back on.

Updating one extension does not touch the others. Your permission and the
extension's own settings are kept, because the identifier stays the same.

## Remove an extension

1. In Notchako's Extensions page, turn the extension off.
2. Drag the app from **Applications** to the Bin.

Notchako then shows it as **Not installed**. Other extensions keep working, and
removing every extension leaves Notchako exactly as it is without them.

The app's own data stays until you remove it:

| Extension | Data it keeps |
| --- | --- |
| NotchWho | `~/Library/Application Support/NotchWho/` (encrypted face profile and any models you installed), a Keychain item named `dev.fnsh.notchwho.vault.v1`, and its preferences (`dev.fnsh.notchwho`). Delete the profile from NotchWho's window before removing the app to remove the profile and its key together. |
| Browser Live Audio | Its preferences (`dev.fnsh.notchako.audio`). |

To also withdraw a permission, remove the app from the list in System Settings >
Privacy & Security.

## Checking a download

Each release lists a SHA-256 checksum and includes a `.sha256` file. In Terminal,
in the folder you downloaded to:

```sh
shasum -a 256 -c BrowserLiveAudio-v1.0.0.dmg.sha256
```

It prints `OK` when the file is intact. Released disk images are signed with a
Developer ID certificate and notarized by Apple, so macOS also checks them when
you open them.
