# Pinax

Small, single-purpose Mac menu bar apps. Each one is a single Swift file with no dependencies, built with one script.

*Pinax* (πίναξ) is Greek for a board or tablet that things are listed on.

## Apps

| App | What it puts in your menu bar |
|---|---|
| [Fable Meter](fable-meter/) | One Claude usage limit as text, e.g. `Fable 30% used · 70% left · Sat` |
| [Flow Switch](flow-switch/) | A one-click on/off switch for Wispr Flow |
| [Shelf](shelf/) | Your last 10 screenshots, ready to drag anywhere |

## Install

You need macOS 13 or later and the Xcode Command Line Tools (`xcode-select --install`).

```bash
git clone https://github.com/prabhuasokan/pinax.git
cd pinax
./fable-meter/build.sh   # or ./flow-switch/build.sh, ./shelf/build.sh
open ~/Applications/FableMeter.app
```

Each `build.sh` compiles the app, signs it locally (ad hoc), and installs it to `~/Applications`. Nothing is downloaded and nothing needs admin rights.

To start an app at login, add it under System Settings → General → Login Items.

To remove an app, quit it from its menu and delete it from `~/Applications`.

## Fable Meter

Shows one Claude usage limit as menu bar text. Click it for every limit Codenotch knows about, with reset times.

**It needs two other things running:**

- [Codenotch](https://hivinz.com), which fetches the usage numbers. Fable Meter makes no network requests of its own; it only reads the readings Codenotch caches in its preferences on your Mac.
- The Claude Code command-line tool, signed in (`claude auth login`). Codenotch borrows that login to read Claude usage.

If the numbers stop updating, the menu bar shows `⚠ Fable stale · 3 hr` instead of an old number. That almost always means the Claude Code login expired; run `claude auth login` and it recovers within a minute.

**Choosing which limit to show.** The default is the Claude limit labelled "Fable". To show a different one, set the provider and the limit's label as they appear in the dropdown, then reopen the app:

```bash
defaults write com.prabhuasokan.fablemeter provider claude
defaults write com.prabhuasokan.fablemeter window "All models"
```

## Flow Switch

A menu bar icon that turns [Wispr Flow](https://wisprflow.ai) on and off.

- Left click: launch Wispr Flow if it is off, quit it if it is on. Turning off takes a few seconds; the icon stays dimmed until it is ready again.
- Right click: Quit Flow Switch.
- Plain bars mean on. Dimmed bars with a slash mean off.

Wispr Flow has to be installed. Flow Switch does not change any of its settings.

## Shelf

A menu bar icon that opens your 10 most recent screenshots.

- Drag any screenshot out of the panel into another app, a chat, an email or a Finder window. It hands over the real file.
- Click a screenshot to see it larger. Click it again, the back arrow, or Esc to return to the list.
- Right click a screenshot to open it, show it in Finder, or copy it.
- The power button in the panel's corner quits Shelf.

It reads the folder macOS saves screenshots to (set in the Screenshot app's Options menu; the Desktop if never changed) and updates as new ones arrive. The first time it opens, macOS asks for permission to read that folder.

## Adding an app

Give each app its own folder with a `main.swift` and a `build.sh`, following the two that are here, and add a row to the table above.
