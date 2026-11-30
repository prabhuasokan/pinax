// Fable Meter: shows one Claude usage limit as text in the menu bar,
// e.g. "Fable 30% used · 70% left · Sat".
//
// It does not fetch anything itself. Codenotch already fetches usage and caches
// it in its preferences (com.vinz.codenotch, key "lastGoodReadings"); this app
// reads that cache. Codenotch therefore has to be running for the numbers to move.
import AppKit

let sourceDomain = "com.vinz.codenotch" as CFString
let sourceKey = "lastGoodReadings" as CFString

// Which limit goes in the menu bar. Change with:
//   defaults write com.prabhuasokan.fablemeter provider claude
//   defaults write com.prabhuasokan.fablemeter window Fable
// The window is matched by its label ("Fable", "All models", "Current session"),
// because Codenotch's ids for the same limit vary (weekly_fable, weekly_scoped).
let headlineProvider = UserDefaults.standard.string(forKey: "provider") ?? "claude"
let headlineWindow: String = {
    let saved = UserDefaults.standard.string(forKey: "window") ?? "Fable"
    return saved == "weekly_fable" ? "Fable" : saved
}()

func isHeadline(_ window: Window) -> Bool {
    window.label.caseInsensitiveCompare(headlineWindow) == .orderedSame || window.id == headlineWindow
}

struct Window: Decodable {
    let id: String
    let label: String
    let usedFraction: Double?
    let resetsAt: Double?   // seconds since 2001-01-01
}

struct Reading: Decodable {
    let id: String
    let displayName: String
    let windows: [Window]
    let fetchedAt: Double?  // seconds since 2001-01-01
}

func loadReadings() -> [Reading] {
    CFPreferencesAppSynchronize(sourceDomain)
    guard let data = CFPreferencesCopyAppValue(sourceKey, sourceDomain) as? Data,
          let readings = try? JSONDecoder().decode([Reading].self, from: data) else {
        return []
    }
    return readings
}

func percent(_ fraction: Double) -> Int {
    Int((min(max(fraction, 0), 1) * 100).rounded())
}

func resetText(_ resetsAt: Double?, long: Bool) -> String? {
    guard let resetsAt else { return nil }
    let date = Date(timeIntervalSinceReferenceDate: resetsAt)
    let formatter = DateFormatter()
    if Calendar.current.isDateInToday(date) {
        formatter.dateFormat = "h:mm a"
    } else {
        formatter.dateFormat = long ? "EEE h:mm a" : "EEE"
    }
    return formatter.string(from: date)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "fablemeter"
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshTitle()
        timer = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            self?.refreshTitle()
        }
    }

    private func refreshTitle() {
        guard let button = item.button else { return }
        let readings = loadReadings()
        guard let reading = readings.first(where: { $0.id == headlineProvider }),
              let window = reading.windows.first(where: isHeadline),
              let used = window.usedFraction else {
            button.title = "\(headlineWindow) —"
            button.toolTip = "No reading yet. Is Codenotch running?"
            return
        }
        button.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        // Codenotch keeps the last good reading forever when it can no longer fetch
        // (for example when the Claude Code login it borrows has expired). Never
        // present that as a current number.
        if isStale(reading, window: window) {
            button.title = "⚠ \(window.label) stale · \(ageText(reading.fetchedAt))"
            button.toolTip = "Codenotch last got \(reading.displayName) usage \(ageText(reading.fetchedAt)) ago. Check the Claude Code sign-in (claude auth login)."
            return
        }
        let usedPct = percent(used)
        var parts = ["\(window.label) \(usedPct)% used", "\(100 - usedPct)% left"]
        if let reset = resetText(window.resetsAt, long: false) {
            parts.append(reset)
        }
        button.title = parts.joined(separator: " · ")
        button.toolTip = "\(reading.displayName) \(window.label) limit"
    }

    // Stale when the reading is over 15 minutes old or its reset time has already passed.
    private func isStale(_ reading: Reading, window: Window?) -> Bool {
        let now = Date().timeIntervalSinceReferenceDate
        if let fetchedAt = reading.fetchedAt, now - fetchedAt > 15 * 60 { return true }
        if let resetsAt = window?.resetsAt, resetsAt < now - 5 * 60 { return true }
        return false
    }

    private func ageText(_ fetchedAt: Double?) -> String {
        guard let fetchedAt else { return "unknown" }
        let minutes = Int(Date().timeIntervalSinceReferenceDate - fetchedAt) / 60
        if minutes < 1 { return "just now" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 48 * 60 { return "\(minutes / 60) hr" }
        return "\(minutes / (24 * 60)) days"
    }

    // Rebuild the dropdown each time it opens so it is always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshTitle()
        menu.removeAllItems()
        let readings = loadReadings()
        if readings.isEmpty {
            menu.addItem(disabled("No readings. Open Codenotch."))
        }
        for reading in readings {
            let age = ageText(reading.fetchedAt)
            if isStale(reading, window: nil) {
                menu.addItem(disabled("⚠ \(reading.displayName) · stale, last updated \(age) ago"))
                if reading.id == "claude" {
                    menu.addItem(disabled("    Sign in to Claude Code in Terminal: claude auth login"))
                }
            } else {
                menu.addItem(disabled("\(reading.displayName) · updated \(age == "just now" ? age : age + " ago")"))
            }
            for window in reading.windows {
                guard let used = window.usedFraction else { continue }
                let usedPct = percent(used)
                var line = "    \(window.label): \(usedPct)% used · \(100 - usedPct)% left"
                if let reset = resetText(window.resetsAt, long: true) {
                    line += " · resets \(reset)"
                }
                menu.addItem(disabled(line))
            }
            menu.addItem(.separator())
        }
        let quit = NSMenuItem(title: "Quit Fable Meter", action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.isEnabled = false
        return menuItem
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
