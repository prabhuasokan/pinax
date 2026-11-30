// Flow Switch: a one-click on/off switch for Wispr Flow in the menu bar.
// Left click toggles Wispr Flow (launch / quit). Right click offers "Quit Flow Switch".
import AppKit

let flowBundleID = "com.electron.wispr-flow"

// Five vertical bars in the style of Wispr Flow's own menu bar icon,
// with a diagonal slash through them when Flow is off.
func barsIcon(slashed: Bool) -> NSImage {
    let size = NSSize(width: 20, height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
        let heights: [CGFloat] = [14, 7, 11, 7, 14]
        let barWidth: CGFloat = 2
        let gap: CGFloat = 2
        let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
        var x = (size.width - total) / 2
        NSColor.black.setFill()
        for height in heights {
            let rect = NSRect(x: x, y: (size.height - height) / 2, width: barWidth, height: height)
            NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            x += barWidth + gap
        }
        if slashed {
            let from = NSPoint(x: 2, y: size.height - 2)
            let to = NSPoint(x: size.width - 2, y: 2)
            // Cut a gap around the slash so it reads clearly against the bars.
            NSGraphicsContext.current?.compositingOperation = .clear
            let gapLine = NSBezierPath()
            gapLine.move(to: from)
            gapLine.line(to: to)
            gapLine.lineWidth = 4.5
            gapLine.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setStroke()
            let slash = NSBezierPath()
            slash.move(to: from)
            slash.line(to: to)
            slash.lineWidth = 1.8
            slash.lineCapStyle = .round
            slash.stroke()
        }
        return true
    }
    image.isTemplate = true
    return image
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var item: NSStatusItem!
    private var busy = false

    private var flowApp: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: flowBundleID).first
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.autosaveName = "flowswitch"
        if let button = item.button {
            button.target = self
            button.action = #selector(clicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            center.addObserver(self, selector: #selector(appsChanged), name: name, object: nil)
        }
        refresh()
    }

    @objc private func appsChanged(_ note: Notification) {
        refresh()
    }

    private func refresh() {
        guard let button = item.button else { return }
        let on = flowApp != nil
        let image = barsIcon(slashed: !on)
        image.accessibilityDescription = on ? "Wispr Flow is on" : "Wispr Flow is off"
        button.image = image
        button.appearsDisabled = !on || busy
        button.toolTip = on ? "Wispr Flow is on. Click to turn off." : "Wispr Flow is off. Click to turn on."
    }

    @objc private func clicked() {
        let event = NSApp.currentEvent
        let secondary = event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true
        if secondary {
            let menu = NSMenu()
            let quit = NSMenuItem(title: "Quit Flow Switch", action: #selector(quit), keyEquivalent: "")
            quit.target = self
            menu.addItem(quit)
            item.menu = menu
            item.button?.performClick(nil)
            item.menu = nil
        } else {
            toggle()
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func toggle() {
        guard !busy else { return }
        busy = true
        refresh()
        if let app = flowApp {
            turnOff(app)
        } else {
            turnOn()
        }
    }

    private func turnOn() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: flowBundleID) else {
            done()
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, _ in
            DispatchQueue.main.async { self.done() }
        }
    }

    // Wispr Flow ignores a normal quit request and keeps running in the background,
    // so ask politely first and then send SIGTERM if it is still there.
    private func turnOff(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        app.terminate()
        DispatchQueue.global().async {
            var waited = 0.0
            while !app.isTerminated && waited < 2.0 {
                Thread.sleep(forTimeInterval: 0.25)
                waited += 0.25
            }
            if !app.isTerminated {
                kill(pid, SIGTERM)
            }
            waited = 0.0
            while !app.isTerminated && waited < 10.0 {
                Thread.sleep(forTimeInterval: 0.25)
                waited += 0.25
            }
            // Relaunching immediately after exit fails, so hold the switch briefly.
            Thread.sleep(forTimeInterval: 2.5)
            DispatchQueue.main.async { self.done() }
        }
    }

    private func done() {
        busy = false
        refresh()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
