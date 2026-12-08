# Pinax

Small, single-purpose Mac utilities. Each one does one job, has as little interface as it can get away with, and is built from its own folder with one script. Some live in the menu bar; some are tiny windowed apps.

*Pinax* (πίναξ) is Greek for a board or tablet that things are listed on.

## Apps

| App | Kind | What it does |
|---|---|---|
| [Fable Meter](fable-meter/) | Menu bar | Shows one Claude usage limit as text, e.g. `Fable 30% used · 70% left · Sat` |
| [Dash ETA](dash-eta/) | Menu bar | Shows your active DoorDash order's status and arrival window, e.g. `Preparing · 10:17–10:32` |
| [Shelf](shelf/) | Menu bar | Keeps your last 10 screenshots ready to drag anywhere |
| [Tape](tape/) | Window | Saves the audio from a YouTube link, trimmed QuickTime-style |

## Install

You need macOS 13 or later (Tape needs 14) and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/prabhuasokan/pinax.git
cd pinax
./fable-meter/build.sh   # or ./dash-eta/build.sh, ./shelf/build.sh, ./tape/build.sh
open ~/Applications/FableMeter.app
```

Each `build.sh` compiles the app, signs it locally (ad hoc), and installs it to `~/Applications`. Building downloads nothing and needs no admin rights.

To start a menu bar app at login, add it under System Settings → General → Login Items.

To remove an app, quit it and delete it from `~/Applications`.

## Fable Meter

Shows one Claude usage limit as menu bar text. Click it for all your Claude limits with their reset times, or to refresh on demand.

**It needs** the Claude Code command-line tool, installed and signed in (`claude auth login`). Fable Meter gets its numbers by asking that tool, the same as typing `/usage` in Claude Code. The call is answered locally, costs nothing and uses none of your limit. Fable Meter never touches your login or the network itself.

It refreshes every 5 minutes, after the Mac wakes, and whenever you open the dropdown.

If it cannot get a reading, the menu bar shows a warning instead of an old number: `⚠ Fable · sign in` when the Claude Code login has expired (run `claude auth login`), or `⚠ Fable stale · 3 hr` when the last reading is too old to trust.

**Choosing which limit to show.** The default is the limit labelled "Fable". To show a different one, set its label as it appears in the dropdown, then reopen the app:

```bash
defaults write com.prabhuasokan.fablemeter window "All models"
```

**Short and full text.** On laptop-sized screens the menu bar text is shortened to `Fable 30% · Sat` so it does not crowd out other icons; on wide displays it shows the full `Fable 30% used · 70% left · Sat`. To force one form everywhere, then reopen the app:

```bash
defaults write com.prabhuasokan.fablemeter style compact   # or: full
```

## Dash ETA

Shows the status and arrival window of your DoorDash order in the menu bar, e.g. `Preparing · 10:17–10:32`, so you do not need the phone's Live Activity. With no order in progress it is just a small bag icon.

**Signing in.** Choose "Sign in to DoorDash…" from its menu and sign in on DoorDash's own page in the window that opens, then close the window. Dash ETA never sees or stores your password; the login is kept by WebKit in the app's own data, and lasts until DoorDash expires it. Email and password is the most dependable way in; "Continue with Google" may refuse to run inside an app window. When the login has expired the menu bar says `sign in`.

**How it reads the order.** DoorDash has no public API for this, so Dash ETA keeps a hidden web view and reads the pages you would: your Orders page for an order in progress, then that order's tracking page. On laptop-sized screens the menu bar shows only the arrival window (`1:19–1:25`) so it stays clear of the notch; wide displays show the stage too (`Pickup · 1:19–1:25`). `defaults write com.prabhuasokan.dasheta style full` (or `compact`) forces one. The text is blue while the Dasher is picking up, orange once the order is on its way, and green when it is delivered. The dropdown shows the store, the status, the arrival window and whether it is on time; "Open Tracking Page" opens the order in Google Chrome.

It checks every 45 seconds while an order is on its way, and every 10 minutes otherwise. Opening the dropdown or "Refresh Now" checks at once, which is the quick way to pick up an order you have just placed.

If DoorDash puts up a "verify you are human" check, the menu bar says `check` and the window opens once so you can clear it yourself. Dash ETA does not try to get past such checks.

Because it reads a web page rather than an API, a DoorDash redesign can break the reading. To save what it last read for fixing it (`~/Library/Caches/DashETA/`, which will include your order details):

```bash
defaults write com.prabhuasokan.dasheta debug -bool true
```

## Shelf

A menu bar icon that opens your 10 most recent screenshots.

- Drag any screenshot out of the panel into another app, a chat, an email or a Finder window. It hands over the real file.
- Click a screenshot to see it larger. Click it again, the back arrow, or Esc to return to the list.
- Right click a screenshot to open it, show it in Finder, or copy it.
- The power button in the panel's corner quits Shelf.

It reads the folder macOS saves screenshots to (set in the Screenshot app's Options menu; the Desktop if never changed) and updates as new ones arrive. The first time it opens, macOS asks for permission to read that folder.

## Tape

A small dark window for saving audio from YouTube, with trimming modelled on QuickTime.

1. Paste a YouTube link and press Return. If a link is already on your clipboard, it is filled in for you. You can also drop a link onto the window.
2. Drag the yellow handles to choose the part you want. Click the waveform to move the playhead; playback stays inside your selection.
3. Save (⌘S) as M4A, MP3 or WAV. An untrimmed M4A is copied as is, with no re-encoding.

| Key | Does |
|---|---|
| Space | Play / pause |
| I / O | Set start / end at the playhead |
| ← / → | Move 1 second (hold ⌥ for 0.1 second) |
| ⌘R | Reset the trim |
| ⌘N | New link |
| Esc | Cancel a download |

**It needs** [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [ffmpeg](https://ffmpeg.org), which do the downloading and the encoding:

```bash
brew install yt-dlp ffmpeg
```

Tape looks for them in `/opt/homebrew/bin`, `/usr/local/bin` and `~/.local/bin`. If downloads start failing, YouTube has usually changed something; `brew upgrade yt-dlp` normally fixes it. Downloads are kept in a temporary folder and deleted when you quit.

## Adding an app

Give each app its own folder with a `main.swift` and a `build.sh`, following the ones that are here, and add a row to the table above.
