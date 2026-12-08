// Dash ETA: shows the status and arrival window of your active DoorDash order
// as text in the menu bar, e.g. "Preparing · 10:17–10:32".
//
// DoorDash has no public API for this, so the app keeps its own small web view,
// signed in to doordash.com by you, and reads the same pages you would look at:
// the Orders page to find an order in progress, then that order's tracking page.
// The web view stays hidden except when you sign in or DoorDash asks for a check.
//
// The app never sees or stores your password. You type it into DoorDash's own
// page; the login cookie is kept by WebKit in this app's own data store.
import AppKit
import WebKit

let ordersURL = URL(string: "https://www.doordash.com/orders")!
let signInURL = URL(string: "https://www.doordash.com/consumer/login/")!

// A plain Safari user agent. The default WKWebView one lacks the "Version/… Safari/…"
// part, which sites treat as an embedded browser.
let safariUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
    + "(KHTML, like Gecko) Version/18.5 Safari/605.1.15"

let activeInterval: TimeInterval = 45        // an order is on its way
let idleInterval: TimeInterval = 10 * 60     // nothing in progress, signed out, or blocked
let deliveredInterval: TimeInterval = 2 * 60 // keep "Delivered" up briefly before going quiet

// defaults write com.prabhuasokan.dasheta debug -bool true
// then each page read is saved to ~/Library/Caches/DashETA/ for tuning the reader.
let debugDumps = UserDefaults.standard.bool(forKey: "debug")
let cacheDir: URL = {
    let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("DashETA")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}()

// MARK: - Reading a page's text

struct Reading {
    var status: String?      // headline as DoorDash words it: "Preparing your order"
    var short: String?       // menu bar word: "Preparing"
    var eta: String?         // "10:17 – 10:32 AM"
    var etaShort: String?    // "10:17–10:32"
    var onTime: Bool = false
    var store: String?
    var finished: Bool = false   // delivered or cancelled

    var hasAnything: Bool { status != nil || eta != nil }
}

/// Order matters: the first pattern that matches a line wins, so the later
/// stages of a delivery are listed before the earlier ones.
let statusPatterns: [(pattern: String, short: String, finished: Bool)] = [
    (#"cancel+ed"#, "Cancelled", true),
    (#"\bdelivered\b|enjoy your order|order (is )?complete"#, "Delivered", true),
    (#"arriving|approaching|almost (here|there)|is (nearby|outside|here)|around the corner"#, "Arriving", false),
    (#"heading (to you|your way)|on (the|its|their) way|headed (to you|your way)|out for delivery"#, "On the way", false),
    (#"pick(ing|ed)? ?up|at the (store|restaurant)|waiting (at|for)|arrived at"#, "Pickup", false),
    (#"heading to (the )?(store|restaurant|merchant)|headed to (the )?(store|restaurant)"#, "Dasher to store", false),
    (#"preparing|being prepared|is being made|making your|cooking"#, "Preparing", false),
    (#"confirming|order confirmed|order placed|order received|order sent|finding (a|your) dasher"#, "Placed", false),
]

func firstMatch(_ pattern: String, in text: String, options: NSRegularExpression.Options = [.caseInsensitive]) -> [String?]? {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: options),
          let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
    return (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
}

func parseETA(_ text: String) -> (long: String, short: String)? {
    let lines = text.components(separatedBy: .newlines)
    let flat = lines.joined(separator: " ")
    // "10:17 – 10:32 AM", "10:17 AM - 10:32 AM", "11:50 AM–12:05 PM"
    let range = #"(?<!\d)(\d{1,2}:\d{2})\s*([AP]M)?\s*(?:[–—-]|to)\s*(\d{1,2}:\d{2})\s*([AP]M)\b"#
    for candidate in lines + [flat] {
        if let m = firstMatch(range, in: candidate), let from = m[1], let to = m[3], let endMeridiem = m[4] {
            let startMeridiem = m[2].map { " " + $0.uppercased() } ?? ""
            return ("\(from)\(startMeridiem) – \(to) \(endMeridiem.uppercased())", "\(from)–\(to)")
        }
    }
    // A single time on a line that is about arrival: "Arrives by 10:32 AM"
    let single = #"(?<!\d)(\d{1,2}:\d{2})\s*([AP]M)\b"#
    for line in lines where firstMatch(#"arriv|estimat|deliver|drop.?off|\beta\b|\bby\b"#, in: line) != nil {
        if let m = firstMatch(single, in: line), let time = m[1], let meridiem = m[2] {
            return ("\(time) \(meridiem.uppercased())", time)
        }
    }
    // "25–35 min" or "12 min"
    for line in lines where line.count < 60 {
        if let m = firstMatch(#"\b(\d{1,3})\s*[–—-]\s*(\d{1,3})\s*min"#, in: line), let a = m[1], let b = m[2] {
            return ("\(a)–\(b) min", "\(a)–\(b) min")
        }
        if let m = firstMatch(#"^\D{0,25}\b(\d{1,3})\s*min(ute)?s?\b"#, in: line), let a = m[1] {
            return ("\(a) min", "\(a) min")
        }
    }
    return nil
}

/// The tracking page's headline carries a copy of itself for screen readers:
/// "Picking up your orderPicking up your order status update". Returns it once.
func tidyHeadline(_ raw: String) -> String {
    var line = raw
    if let m = firstMatch(#"^(.*?)\s*status update$"#, in: line), let body = m[1] { line = body }
    let half = line.count / 2
    if line.count >= 8, line.count % 2 == 0, line.prefix(half) == line.suffix(half) { line = String(line.prefix(half)) }
    return line.trimmingCharacters(in: .whitespaces)
}

/// Reads a tracking page (or an in-progress card on the Orders page).
/// `headings` are the page's heading elements in order; they are tried before the body text.
func parseTracking(text: String, headings: [String]) -> Reading {
    var reading = Reading()
    let lines = text.components(separatedBy: .newlines)
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }

    search: for candidate in (headings + lines).map(tidyHeadline) where candidate.count <= 70 {
        for entry in statusPatterns where firstMatch(entry.pattern, in: candidate) != nil {
            reading.status = candidate
            reading.short = entry.short
            reading.finished = entry.finished
            break search
        }
    }
    if let eta = parseETA(text) {
        reading.eta = eta.long
        reading.etaShort = eta.short
    }
    reading.onTime = lines.contains { $0.caseInsensitiveCompare("On time") == .orderedSame }
    for candidate in headings + lines where candidate.count <= 80 {
        if let m = firstMatch(#"(?:order|delivery|pickup) from\s+(.{2,60}?)\s*$"#, in: candidate), let name = m[1] {
            reading.store = name
            break
        }
    }
    // The tracking page lists the store right under "Order details".
    if reading.store == nil, let index = lines.firstIndex(where: { $0.caseInsensitiveCompare("Order details") == .orderedSame }),
       index + 1 < lines.count, lines[index + 1].count <= 60 {
        reading.store = lines[index + 1]
    }
    return reading
}

/// Best guess at the store name from an in-progress card on the Orders page:
/// the first line that is not a label, a status, a price, a date or a button.
func storeFromCard(_ text: String) -> String? {
    let skip = #"^(in progress|completed|orders?|view (order|receipt|store)|track( order)?|help|get help|reorder|on time|\d+ items?.*|.*\$\d.*|.*\b\d{1,2}:\d{2}\b.*|.*\b(mon|tue|wed|thu|fri|sat|sun)[a-z]*,.*)$"#
    for raw in text.components(separatedBy: .newlines) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard line.count >= 2, line.count <= 60 else { continue }
        if firstMatch(skip, in: line) != nil { continue }
        if statusPatterns.contains(where: { firstMatch($0.pattern, in: line) != nil }) { continue }
        return line
    }
    return nil
}

// MARK: - What the page script hands back

/// Runs in the page. Text- and role-based on purpose: DoorDash's class names are hashed.
let pageScript = #"""
(function () {
  const clean = s => (s || '').replace(/\s+/g, ' ').trim();
  const out = {
    href: location.href,
    title: document.title,
    text: (document.body ? document.body.innerText : '').slice(0, 12000),
  };
  out.headings = [...document.querySelectorAll('h1,h2,h3,[role=heading]')]
    .map(e => clean(e.innerText)).filter(Boolean).slice(0, 40);
  const info = a => ({ href: a.href, text: clean(a.innerText).slice(0, 200), aria: a.getAttribute('aria-label') || '' });
  const anchors = [...document.querySelectorAll('a[href]')].filter(a => a.host === location.host);
  out.trackLinks = anchors.filter(a => /\/doubledash\/|\/orders\/track|\/track\b/.test(a.pathname)).map(info).slice(0, 5);
  out.allPaths = [...new Set(anchors.map(a => a.pathname))].slice(0, 80);

  // The "In Progress" block on the Orders page: climb from its label until the
  // next step up would also take in the "Completed" list.
  const hasCompleted = e => /(^|\n)\s*completed\s*(\n|$)/i.test(e.innerText || '');
  const label = [...document.querySelectorAll('h1,h2,h3,h4,span,div,p')]
    .find(e => e.children.length === 0 && /^in progress$/i.test(clean(e.textContent)));
  if (label) {
    let node = label;
    while (node.parentElement && node.parentElement !== document.body
           && !hasCompleted(node.parentElement) && (node.parentElement.innerText || '').length < 3000) {
      node = node.parentElement;
    }
    let text = node.innerText || '';
    let links = [...node.querySelectorAll('a[href]')];
    if (clean(text).length < 20) {
      // The label is on its own; the cards are the siblings that follow it.
      for (let s = node.nextElementSibling; s && !/^completed$/i.test(clean(s.innerText)); s = s.nextElementSibling) {
        text += '\n' + (s.innerText || '');
        links = links.concat([...s.querySelectorAll('a[href]')]);
        if (s.matches('a[href]')) links.push(s);
        if (text.length > 3000) break;
      }
    }
    out.inProgress = { text: text.slice(0, 3000), links: links.filter(a => a.host === location.host).map(info).slice(0, 10) };
  }
  return JSON.stringify(out);
})()
"""#

struct PageLink: Decodable {
    let href: String
    let text: String
    let aria: String
}

struct Page: Decodable {
    struct InProgress: Decodable {
        let text: String
        let links: [PageLink]
    }
    let href: String
    let title: String
    let text: String
    let headings: [String]
    let trackLinks: [PageLink]
    let allPaths: [String]
    let inProgress: InProgress?
}

func looksLikeSignIn(_ page: Page) -> Bool {
    guard let url = URL(string: page.href) else { return false }
    let host = url.host ?? ""
    if host.hasPrefix("identity.") || url.path.contains("/login") || url.path.contains("/signin")
        || url.path.contains("/auth") { return true }
    // The Orders page itself, but rendered for a visitor.
    let lines = Set(page.text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
    return lines.contains("sign in") && lines.contains("sign up")
}

/// A bot check or block page. These are for the person to clear, in the window; the app only notices them.
func looksLikeChallenge(_ page: Page, httpStatus: Int?) -> Bool {
    if let httpStatus, httpStatus == 403 || httpStatus == 429 { return true }
    if firstMatch(#"just a moment|attention required|access denied|are you a robot|security check"#, in: page.title) != nil {
        return true
    }
    return page.text.count < 2500 && firstMatch(
        #"verify(ing)? (that )?you are (a )?human|press (&|and) hold|unusual (activity|traffic)|are you a robot|access denied|checking your browser|you have been blocked"#,
        in: page.text) != nil
}

// MARK: - App

#if !PARSETEST

struct Order {
    var reading: Reading
    var store: String?
    var url: URL
}

enum State {
    case starting
    case signedOut
    case challenge
    case noOrder
    case active(Order)
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate,
                         WKNavigationDelegate, WKUIDelegate {
    private var item: NSStatusItem!
    private var window: NSWindow!
    private var webView: WKWebView!
    private var timer: Timer?
    private var watchdog: Timer?

    private var state: State = .starting
    private var lastError: String?
    private var checkedAt: Date?

    private var loading = false
    private var loadingTracking = false   // false: the Orders page
    private var trackingURL: URL?
    private var cardStore: String?
    private var trackingMisses = 0
    private var httpStatus: Int?
    private var lastSampleLength = -1
    private var challengeShown = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMainMenu()

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "dasheta"
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        item.button?.imagePosition = .imageLeading
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()   // persistent: the sign-in survives relaunches
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 800), configuration: config)
        webView.customUserAgent = safariUserAgent
        webView.navigationDelegate = self
        webView.uiDelegate = self

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 800),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Dash ETA · DoorDash"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = webView
        window.center()

        refreshTitle()
        poll()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        // Switching between the laptop screen and an external display changes the title form.
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // Without an Edit menu, ⌘V and friends do nothing in the sign-in window.
    private func buildMainMenu() {
        let main = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = NSMenu()
        appItem.submenu?.addItem(withTitle: "Quit Dash ETA", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(appItem)
        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        editItem.submenu = edit
        main.addItem(editItem)
        NSApp.mainMenu = main
    }

    @objc private func didWake() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { self.poll() }
    }

    // MARK: Polling

    private func schedule(_ interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in self?.poll() }
    }

    private var nextInterval: TimeInterval {
        if case .active(let order) = state { return order.reading.finished ? deliveredInterval : activeInterval }
        return idleInterval
    }

    /// One check. Never navigates while the window is up: the person is using the page.
    @objc private func poll() {
        guard !window.isVisible, !loading else { return }
        if let trackingURL {
            load(trackingURL, tracking: true)
        } else {
            load(ordersURL, tracking: false)
        }
    }

    private func load(_ url: URL, tracking: Bool) {
        loading = true
        loadingTracking = tracking
        httpStatus = nil
        lastSampleLength = -1
        webView.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30))
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 60, repeats: false) { [weak self] _ in
            self?.finish(error: "DoorDash did not answer in time")
        }
    }

    private func finish(error: String? = nil) {
        guard loading else { return }
        loading = false
        watchdog?.invalidate()
        lastError = error
        if error == nil { checkedAt = Date() }
        refreshTitle()
        schedule(nextInterval)
    }

    /// The page is a single-page app: after the load event, read it every 1.5 s
    /// until its text stops growing (or it is plainly a sign-in or check page).
    private func sample(attempt: Int) {
        guard loading else { return }
        webView.evaluateJavaScript(pageScript) { [weak self] result, _ in
            guard let self, self.loading else { return }
            guard let json = result as? String, let data = json.data(using: .utf8),
                  let page = try? JSONDecoder().decode(Page.self, from: data) else {
                if attempt < 12 {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.sample(attempt: attempt + 1) }
                } else {
                    self.finish(error: "Could not read the DoorDash page")
                }
                return
            }
            let settled = page.text.count > 200 && page.text.count == self.lastSampleLength
            self.lastSampleLength = page.text.count
            let obvious = attempt >= 2 && (looksLikeSignIn(page) || looksLikeChallenge(page, httpStatus: self.httpStatus))
            if !settled && !obvious && attempt < 12 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.sample(attempt: attempt + 1) }
                return
            }
            self.handle(page)
        }
    }

    private func handle(_ page: Page) {
        dump(page)
        if looksLikeChallenge(page, httpStatus: httpStatus) {
            state = .challenge
            finish()
            // Bring the page up once so the check can be cleared by hand; after that it waits in the menu.
            if !challengeShown {
                challengeShown = true
                showWindow()
            }
            return
        }
        challengeShown = false
        if looksLikeSignIn(page) {
            state = .signedOut
            trackingURL = nil
            finish()
            return
        }

        if loadingTracking {
            var reading = parseTracking(text: page.text, headings: page.headings)
            if reading.hasAnything, let url = URL(string: page.href) ?? trackingURL {
                trackingMisses = 0
                if reading.store == nil { reading.store = cardStore }
                state = .active(Order(reading: reading, store: reading.store, url: url))
                if reading.finished { trackingURL = nil }   // next check goes back to the Orders page
                finish()
            } else {
                // Not a tracking page any more (order closed, or the link moved). Start over from Orders.
                trackingMisses += 1
                trackingURL = nil
                loading = false
                if trackingMisses <= 2 { load(ordersURL, tracking: false) } else { state = .noOrder; finish() }
            }
            return
        }

        // The Orders page.
        let links = (page.inProgress?.links ?? []) + page.trackLinks
        let tracking = links.first { $0.href.contains("/doubledash/") || $0.href.contains("/track") }
            ?? page.inProgress?.links.first { $0.href.contains("/orders/") }
        if let card = page.inProgress { cardStore = storeFromCard(card.text) }
        if let tracking, let url = URL(string: tracking.href) {
            trackingURL = url
            loading = false
            load(url, tracking: true)
        } else if let card = page.inProgress {
            // In progress, but no link found to follow: show what the card itself says.
            var reading = parseTracking(text: card.text, headings: [])
            if reading.status == nil { reading.status = "In progress"; reading.short = "In progress" }
            state = .active(Order(reading: reading, store: cardStore, url: ordersURL))
            finish()
        } else {
            state = .noOrder
            trackingMisses = 0
            finish()
        }
    }

    private func dump(_ page: Page) {
        guard debugDumps else { return }
        let name = loadingTracking ? "tracking" : "orders"
        var body = "URL: \(page.href)\nTITLE: \(page.title)\nHTTP: \(httpStatus.map(String.init) ?? "-")\n"
        body += "HEADINGS: \(page.headings)\nTRACK LINKS: \(page.trackLinks.map(\.href))\nPATHS: \(page.allPaths)\n"
        body += "IN PROGRESS: \(page.inProgress.map { "\($0.links.map(\.href))\n\($0.text)" } ?? "-")\n\n\(page.text)\n"
        try? body.write(to: cacheDir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Web view

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame, let http = navigationResponse.response as? HTTPURLResponse {
            httpStatus = http.statusCode
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if loading {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.sample(attempt: 0) }
            return
        }
        // The sign-in window is up and DoorDash has just landed back on its own site:
        // the sign-in went through. Put the window away and read the order.
        if window.isVisible, case .signedOut = state, let url = webView.url,
           url.host == "www.doordash.com", !url.path.contains("login"), !url.path.contains("auth") {
            window.close()   // windowWillClose starts the check
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(error: error.localizedDescription)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }   // a redirect replaced the load
        finish(error: error.localizedDescription)
    }

    // "Continue with Google/Apple" and similar open a new window; keep it in this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil { webView.load(navigationAction.request) }
        return nil
    }

    // MARK: Window

    private func showWindow() {
        timer?.invalidate()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func signIn() {
        loading = false
        watchdog?.invalidate()
        showWindow()
        webView.load(URLRequest(url: signInURL))
    }

    @objc private func showCheck() {
        showWindow()
    }

    // Closing the window means "done": look again straight away.
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.trackingURL = nil
            self.poll()
        }
    }

    // MARK: Menu bar

    // The short form (just the arrival window, "1:19–1:25") keeps the menu bar from
    // running under the notch on laptop screens; wide displays get "Pickup · 1:19–1:25".
    // Force either with
    //   defaults write com.prabhuasokan.dasheta style compact   (or: full)
    private var usesCompactTitle: Bool {
        switch UserDefaults.standard.string(forKey: "style") {
        case "compact": return true
        case "full": return false
        default:
            let screen = item.button?.window?.screen ?? NSScreen.main
            return (screen?.frame.width ?? 0) < 2000
        }
    }

    @objc private func screensChanged() {
        refreshTitle()
    }

    private func refreshTitle() {
        guard let button = item.button else { return }
        let icon = NSImage(systemSymbolName: "takeoutbag.and.cup.and.straw", accessibilityDescription: "DoorDash order")
        icon?.isTemplate = true
        button.image = icon
        var tint: NSColor?
        defer {
            // The menu bar draws titles and template icons in its own single colour and
            // ignores a tint, so a coloured stage is drawn as one picture: icon and text.
            button.setAccessibilityTitle(button.title)
            if let tint {
                button.image = stagePicture(text: button.title, color: tint, font: button.font ?? NSFont.menuBarFont(ofSize: 0))
                button.title = ""
            }
        }
        switch state {
        case .starting:
            button.title = ""
            button.toolTip = "Checking DoorDash"
        case .signedOut:
            button.title = " sign in"
            button.toolTip = "Sign in to DoorDash from this menu"
        case .challenge:
            button.title = " check"
            button.toolTip = "DoorDash is asking for a check. Open it from this menu."
        case .noOrder:
            button.title = ""
            button.toolTip = "No DoorDash order in progress"
        case .active(let order):
            // Once delivered, any time on the page is no longer an arrival estimate.
            let eta = order.reading.finished ? nil : order.reading.etaShort
            if usesCompactTitle, let eta {
                // The colour already says the stage, so the time alone is enough next to the notch.
                button.title = " " + eta
            } else {
                button.title = " " + [order.reading.short, eta].compactMap { $0 }.joined(separator: " · ")
            }
            tint = stageColor(order.reading.short)
            button.toolTip = [order.store, order.reading.status].compactMap { $0 }.joined(separator: " · ")
        }
    }

    /// Blue while the Dasher is at or going to the store, orange once the food is
    /// moving towards you, green when it has arrived. Placed and Preparing stay plain.
    private func stageColor(_ short: String?) -> NSColor? {
        switch short {
        case "Dasher to store", "Pickup": return .systemBlue
        case "On the way", "Arriving": return .systemOrange
        case "Delivered": return .systemGreen
        case "Cancelled": return .systemRed
        default: return nil
        }
    }

    private func stagePicture(text: String, color: NSColor, font: NSFont) -> NSImage {
        let label = NSAttributedString(string: text, attributes: [.foregroundColor: color, .font: font])
        let symbol = NSImage(systemSymbolName: "takeoutbag.and.cup.and.straw", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: font.pointSize, weight: .regular)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color])))
        let iconSize = symbol?.size ?? .zero
        let textSize = label.size()
        let height = max(18, ceil(max(iconSize.height, textSize.height)))
        let picture = NSImage(size: NSSize(width: ceil(iconSize.width + textSize.width), height: height), flipped: false) { _ in
            symbol?.draw(in: NSRect(x: 0, y: (height - iconSize.height) / 2, width: iconSize.width, height: iconSize.height))
            label.draw(at: NSPoint(x: iconSize.width, y: (height - textSize.height) / 2))
            return true
        }
        picture.isTemplate = false
        return picture
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if checkedAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true { poll() }
        menu.removeAllItems()

        switch state {
        case .starting:
            menu.addItem(disabled("Checking DoorDash…"))
        case .signedOut:
            menu.addItem(disabled("Not signed in to DoorDash"))
        case .challenge:
            menu.addItem(disabled("DoorDash is asking for a check"))
            menu.addItem(action("Open the Check…", #selector(showCheck)))
        case .noOrder:
            menu.addItem(disabled("No order in progress"))
        case .active(let order):
            if let store = order.store { menu.addItem(disabled(store)) }
            if let status = order.reading.status { menu.addItem(disabled(status)) }
            if let eta = order.reading.eta {
                menu.addItem(disabled("Arrives \(eta)" + (order.reading.onTime ? " · On time" : "")))
            } else if order.reading.onTime {
                menu.addItem(disabled("On time"))
            }
            menu.addItem(.separator())
            menu.addItem(action("Open Tracking Page", #selector(openTracking)))
        }
        if let lastError { menu.addItem(disabled("⚠ \(lastError)")) }
        if let checkedAt {
            let seconds = Int(Date().timeIntervalSince(checkedAt))
            menu.addItem(disabled("Checked \(seconds < 60 ? "just now" : "\(seconds / 60) min ago")"))
        }
        menu.addItem(.separator())
        menu.addItem(action("Sign in to DoorDash…", #selector(signIn)))
        menu.addItem(action("Refresh Now", #selector(refreshNow), key: "r"))
        menu.addItem(action("Quit Dash ETA", #selector(quit), key: "q"))
    }

    @objc private func refreshNow() {
        if window.isVisible { window.close() } else { poll() }
    }

    @objc private func openTracking() {
        guard case .active(let order) = state else { return }
        if let chrome = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") {
            NSWorkspace.shared.open([order.url], withApplicationAt: chrome, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(order.url)
        }
    }

    private func disabled(_ title: String) -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        menuItem.isEnabled = false
        return menuItem
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let menuItem = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        menuItem.target = self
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

#else

// Reader check, no app: `swiftc -D PARSETEST main.swift -o reader && ./reader page.txt`
// prints what the menu bar would show for a saved copy of a page's text.
for path in CommandLine.arguments.dropFirst() {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { print("\(path): unreadable"); continue }
    let reading = parseTracking(text: text, headings: [])
    let title = [reading.short, reading.etaShort].compactMap { $0 }.joined(separator: " · ")
    print("\(path)\n  title:  \(title)\n  status: \(reading.status ?? "-")\n  eta:    \(reading.eta ?? "-")"
        + "\n  onTime: \(reading.onTime)\n  store:  \(reading.store ?? storeFromCard(text) ?? "-")")
}

#endif
