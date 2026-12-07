// Fable Meter: shows one Claude usage limit as text in the menu bar,
// e.g. "Fable 30% used · 70% left · Sat".
//
// It gets the numbers by asking the Claude Code command-line tool, the same way
// typing /usage in Claude Code does:
//
//   claude -p "/usage" --output-format json --no-session-persistence
//
// That call is answered locally by the CLI: it costs nothing and uses none of
// your limit. The CLI holds the login and renews it; this app never touches
// credentials or the network itself.
import AppKit

// Which limit goes in the menu bar, matched by its label in the dropdown
// ("Fable", "All models", "Current session"). Change with:
//   defaults write com.prabhuasokan.fablemeter window "All models"
let headlineWindow: String = {
    let saved = UserDefaults.standard.string(forKey: "window") ?? "Fable"
    return saved == "weekly_fable" ? "Fable" : saved
}()

let pollInterval: TimeInterval = 5 * 60
let staleAfter: TimeInterval = 16 * 60

struct Limit {
    let label: String      // "Fable", "All models", "Current session"
    let usedPercent: Int
    let resetsAt: Date?
}

enum FetchError: Error {
    case cliMissing
    case notSignedIn
    case failed(String)

    var title: String {
        switch self {
        case .cliMissing: return "Claude Code not found"
        case .notSignedIn: return "sign in"
        case .failed: return "no reading"
        }
    }

    var hint: String {
        switch self {
        case .cliMissing: return "Install the Claude Code command-line tool, then run: claude auth login"
        case .notSignedIn: return "Sign in to Claude Code in Terminal: claude auth login"
        case .failed(let message): return message
        }
    }
}

// MARK: - Asking the CLI

func findClaude() -> String? {
    let home = NSHomeDirectory()
    let candidates = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude",
                      "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
    return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Runs `claude -p "/usage"` and returns the limits it reports. Blocks; call off the main thread.
func fetchLimits() -> Result<[Limit], FetchError> {
    guard let claude = findClaude() else { return .failure(.cliMissing) }

    // A fixed working folder, so the CLI does not pick up some project's settings
    // or leave a new project folder behind on every call.
    let workDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("FableMeter")
    try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

    let process = Process()
    process.executableURL = URL(fileURLWithPath: claude)
    process.arguments = ["-p", "/usage", "--output-format", "json", "--no-session-persistence"]
    process.currentDirectoryURL = workDir
    process.standardInput = FileHandle.nullDevice
    let stdout = Pipe()
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    do {
        try process.run()
    } catch {
        return .failure(.failed("Could not run \(claude)"))
    }
    let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timeout)
    let data = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    timeout.cancel()

    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    let text = (object?["result"] as? String) ?? String(data: data, encoding: .utf8) ?? ""
    let limits = parseLimits(text)
    if !limits.isEmpty { return .success(limits) }

    let lower = text.lowercased()
    if lower.contains("log in") || lower.contains("login") || lower.contains("logged in")
        || lower.contains("authenticat") || lower.contains("sign in") {
        return .failure(.notSignedIn)
    }
    let firstLine = text.split(separator: "\n").first.map(String.init) ?? "claude /usage gave no answer"
    return .failure(.failed(String(firstLine.prefix(90))))
}

/// Picks lines such as
///   "Current week (Fable): 24% used · resets Dec 5 at 4pm (America/New_York)"
/// out of the /usage text.
func parseLimits(_ text: String) -> [Limit] {
    guard let pattern = try? NSRegularExpression(
        pattern: #"^\s*(.+?):\s*(\d{1,3})% used(?:\s*·\s*resets\s+(.+?))?\s*$"#) else { return [] }
    var limits: [Limit] = []
    for line in text.components(separatedBy: .newlines) {
        let range = NSRange(line.startIndex..., in: line)
        guard let match = pattern.firstMatch(in: line, range: range),
              let labelRange = Range(match.range(at: 1), in: line),
              let percentRange = Range(match.range(at: 2), in: line),
              let used = Int(line[percentRange]) else { continue }
        let reset = Range(match.range(at: 3), in: line).flatMap { parseReset(String(line[$0])) }
        limits.append(Limit(label: shortLabel(String(line[labelRange])),
                            usedPercent: min(max(used, 0), 100), resetsAt: reset))
    }
    return limits
}

/// "Current week (Fable)" → "Fable", "Current week (all models)" → "All models".
func shortLabel(_ label: String) -> String {
    guard let open = label.firstIndex(of: "("), let close = label.lastIndex(of: ")"), open < close else {
        return label
    }
    let inner = String(label[label.index(after: open)..<close])
    return inner.prefix(1).uppercased() + inner.dropFirst()
}

/// Parses "Dec 5 at 4pm (America/New_York)", "Dec 5 at 4:30pm (…)" or a bare "1pm (…)".
func parseReset(_ raw: String) -> Date? {
    var body = raw.trimmingCharacters(in: .whitespaces)
    var zone = TimeZone.current
    if let open = body.lastIndex(of: "("), let close = body.lastIndex(of: ")"), open < close {
        let name = String(body[body.index(after: open)..<close])
        zone = TimeZone(identifier: name) ?? zone
        body = String(body[..<open]).trimmingCharacters(in: .whitespaces)
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = zone
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let now = Date()
    let year = calendar.component(.year, from: now)

    // With a date: the year is not given, so take the next occurrence.
    for format in ["MMM d 'at' ha", "MMM d 'at' h:mma", "MMM d, ha", "MMM d, h:mma"] {
        formatter.dateFormat = "yyyy " + format
        for candidateYear in [year, year + 1] {
            if let date = formatter.date(from: "\(candidateYear) \(body)"),
               date > now.addingTimeInterval(-2 * 24 * 3600) {
                return date
            }
        }
    }
    // Time only: today, or tomorrow if that time has passed.
    let dayFormatter = DateFormatter()
    dayFormatter.locale = formatter.locale
    dayFormatter.timeZone = zone
    dayFormatter.dateFormat = "yyyy MMM d"
    let today = dayFormatter.string(from: now)
    for format in ["ha", "h:mma"] {
        formatter.dateFormat = "yyyy MMM d " + format
        if let date = formatter.date(from: "\(today) \(body)") {
            return date < now.addingTimeInterval(-5 * 60) ? date.addingTimeInterval(24 * 3600) : date
        }
    }
    return nil
}

// MARK: - Text helpers

func resetText(_ date: Date?, long: Bool) -> String? {
    guard let date else { return nil }
    let formatter = DateFormatter()
    if Calendar.current.isDateInToday(date) {
        formatter.dateFormat = "h:mm a"
    } else {
        formatter.dateFormat = long ? "EEE h:mm a" : "EEE"
    }
    return formatter.string(from: date)
}

func ageText(_ date: Date?) -> String {
    guard let date else { return "never" }
    let minutes = Int(Date().timeIntervalSince(date)) / 60
    if minutes < 1 { return "just now" }
    if minutes < 60 { return "\(minutes) min" }
    if minutes < 48 * 60 { return "\(minutes / 60) hr" }
    return "\(minutes / (24 * 60)) days"
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var item: NSStatusItem!
    private var timer: Timer?
    private var limits: [Limit] = []
    private var fetchedAt: Date?
    private var lastError: FetchError?
    private var fetching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "fablemeter"
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        refreshTitle()
        fetch()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in
            self?.fetch()
        }
        // The timer does not run while the Mac sleeps; catch up shortly after waking.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        // Switching between the laptop screen and an external display changes the title form.
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func screensChanged() {
        refreshTitle()
    }

    @objc private func didWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.fetch() }
    }

    @objc private func fetch() {
        guard !fetching else { return }
        fetching = true
        DispatchQueue.global(qos: .utility).async {
            let result = fetchLimits()
            DispatchQueue.main.async {
                self.fetching = false
                switch result {
                case .success(let limits):
                    self.limits = limits
                    self.fetchedAt = Date()
                    self.lastError = nil
                case .failure(let error):
                    // Keep the last reading; refreshTitle flags it once it is too old.
                    self.lastError = error
                }
                self.refreshTitle()
            }
        }
    }

    private var headline: Limit? {
        limits.first { $0.label.caseInsensitiveCompare(headlineWindow) == .orderedSame }
    }

    // A reading is stale when it is too old or its reset time has already passed.
    // A stale number is never shown as if it were current.
    private var isStale: Bool {
        guard let fetchedAt else { return true }
        if Date().timeIntervalSince(fetchedAt) > staleAfter { return true }
        if let reset = headline?.resetsAt, reset < fetchedAt { return true }
        return false
    }

    // The short form ("Fable 13% · Sat") keeps the menu bar from overflowing on
    // laptop screens; wide displays get the full text. Force either with
    //   defaults write com.prabhuasokan.fablemeter style compact   (or: full)
    private var usesCompactTitle: Bool {
        switch UserDefaults.standard.string(forKey: "style") {
        case "compact": return true
        case "full": return false
        default:
            let screen = item.button?.window?.screen ?? NSScreen.main
            return (screen?.frame.width ?? 0) < 2000
        }
    }

    private func refreshTitle() {
        guard let button = item.button else { return }
        guard let limit = headline, !isStale else {
            if let lastError {
                button.title = "⚠ \(headlineWindow) · \(lastError.title)"
                button.toolTip = lastError.hint
            } else if fetchedAt == nil {
                button.title = "\(headlineWindow) …"
                button.toolTip = "Reading usage from Claude Code"
            } else if headline == nil {
                button.title = "\(headlineWindow) —"
                button.toolTip = "Claude Code reported no limit called \"\(headlineWindow)\". See the dropdown for the ones it has."
            } else {
                button.title = "⚠ \(headlineWindow) stale · \(ageText(fetchedAt))"
                button.toolTip = "Last reading was \(ageText(fetchedAt)) ago."
            }
            return
        }
        var parts = usesCompactTitle
            ? ["\(limit.label) \(limit.usedPercent)%"]
            : ["\(limit.label) \(limit.usedPercent)% used", "\(100 - limit.usedPercent)% left"]
        if let reset = resetText(limit.resetsAt, long: false) {
            parts.append(reset)
        }
        button.title = parts.joined(separator: " · ")
        button.toolTip = "Claude \(limit.label) limit"
    }

    // Rebuild the dropdown each time it opens, and refresh if the reading is over a minute old.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if fetchedAt.map({ Date().timeIntervalSince($0) > 60 }) ?? true {
            fetch()
        }
        refreshTitle()
        menu.removeAllItems()

        if let lastError {
            menu.addItem(disabled("⚠ \(lastError.hint)"))
            menu.addItem(.separator())
        }
        if limits.isEmpty {
            menu.addItem(disabled(fetching ? "Reading usage…" : "No reading yet"))
        } else {
            let age = ageText(fetchedAt)
            menu.addItem(disabled("Claude · updated \(age == "just now" ? age : age + " ago")"))
            for limit in limits {
                var line = "    \(limit.label): \(limit.usedPercent)% used · \(100 - limit.usedPercent)% left"
                if let reset = resetText(limit.resetsAt, long: true) {
                    line += " · resets \(reset)"
                }
                menu.addItem(disabled(line))
            }
        }
        menu.addItem(.separator())
        let refresh = NSMenuItem(title: "Refresh Now", action: #selector(fetch), keyEquivalent: "r")
        refresh.target = self
        menu.addItem(refresh)
        let quit = NSMenuItem(title: "Quit Fable Meter", action: #selector(quit), keyEquivalent: "q")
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
