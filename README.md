# Pinax

Small, single-purpose Mac utilities. Each one does one job, has as little interface as it can get away with, and is built from its own folder with one script. Some live in the menu bar; some are tiny windowed apps.

*Pinax* (πίναξ) is Greek for a board or tablet that things are listed on.

## Apps

| App | Kind | What it does |
|---|---|---|
| [Fable Meter](fable-meter/) | Menu bar | Shows one Claude usage limit as text, e.g. `Fable 30% used · 70% left · Sat` |
| [Shelf](shelf/) | Menu bar | Keeps your last 10 screenshots ready to drag anywhere |
| [Tape](tape/) | Window | Saves the audio from a YouTube link, trimmed QuickTime-style |

## Install

You need macOS 13 or later (Tape needs 14) and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/prabhuasokan/pinax.git
cd pinax
./fable-meter/build.sh   # or ./shelf/build.sh, ./tape/build.sh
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
