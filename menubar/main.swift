// airlock menu bar app: which client workspaces are decrypted right now, the
// hours worked today, open / close, lock all. Everything it knows and does
// goes through the airlock CLI (`list --porcelain`, `open`, `close`), so the
// rules stay in one place. Built and installed by `airlock menubar install`.

import AppKit

let airlockPath: String = {
    if let p = ProcessInfo.processInfo.environment["AIRLOCK_BIN"], !p.isEmpty { return p }
    return NSHomeDirectory() + "/.local/bin/airlock"
}()

/// Runs airlock with the given arguments, off the main thread. GUI apps start
/// with a short PATH, so Homebrew's folders are added (op, bw for volume
/// passwords). The working directory is / : never hold a client volume.
func runAirlock(_ args: [String], completion: @escaping (Int32, String) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = [airlockPath] + args
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        var env = ProcessInfo.processInfo.environment
        let home = NSHomeDirectory()
        env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        var text = ""
        var status: Int32 = 127
        do {
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            text = String(decoding: data, as: UTF8.self)
            status = p.terminationStatus
        } catch {
            text = "airlock not found at \(airlockPath)"
        }
        DispatchQueue.main.async { completion(status, text) }
    }
}

/// The last lines of airlock's output, without its "airlock: " prefixes, short
/// enough for a notification.
func shortMessage(_ text: String) -> String {
    let lines = text.split(separator: "\n").map { $0.replacingOccurrences(of: "airlock: ", with: "") }
    return String(lines.suffix(2).joined(separator: " ").prefix(200))
}

/// A notification through osascript: the text goes in as an argument, never
/// as part of the script.
func notify(_ message: String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    p.arguments = ["-e", "on run argv", "-e", "display notification (item 1 of argv) with title \"airlock\"", "-e", "end run", message]
    try? p.run()
}

final class MenuBar: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var clients: [Client] = []
    var lastError: String?
    var timer: Timer?

    func applicationDidFinishLaunching(_ note: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        item.button?.imagePosition = .imageLeading
        render()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in self?.refresh() }
        // a volume coming or going changes the picture at once
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    func refresh() {
        runAirlock(["list", "--porcelain"]) { [weak self] status, text in
            guard let self else { return }
            if status == 0 { self.clients = parseClients(text); self.lastError = nil }
            else { self.lastError = shortMessage(text).isEmpty ? "airlock list failed" : shortMessage(text) }
            self.render()
        }
    }

    func render() {
        let anyOpen = clients.contains(where: \.isOpen)
        if let b = item.button {
            b.image = lastError != nil
                ? NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: "airlock: error")
                : lockGlyph(open: anyOpen)
            b.image?.isTemplate = true
            let t = statusTitle(clients)
            b.title = t.isEmpty ? "" : " " + t
        }
        let menu = item.menu ?? NSMenu()
        menu.removeAllItems()

        if let e = lastError {
            menu.addItem(disabled(e))
            menu.addItem(.separator())
        }
        let open = clients.filter(\.isOpen), closed = clients.filter { !$0.isOpen }
        if !open.isEmpty {
            menu.addItem(disabled("Open (decrypted)"))
            for c in open {
                let entry = NSMenuItem(title: "\(c.name)    \(hoursText(c.minutesToday)) today", action: nil, keyEquivalent: "")
                let sub = NSMenu()
                sub.addItem(action("Open a terminal", #selector(openClient(_:)), c.name))
                sub.addItem(action("Hours today", #selector(hoursToday(_:)), c.name))
                sub.addItem(.separator())
                sub.addItem(action("Close", #selector(closeClient(_:)), c.name))
                entry.submenu = sub
                menu.addItem(entry)
            }
            menu.addItem(.separator())
            let lock = action("Lock all", #selector(lockAll), nil)
            lock.image = lockGlyph(open: false, height: 14)
            lock.keyEquivalent = "l"
            menu.addItem(lock)
            menu.addItem(.separator())
        }
        if !closed.isEmpty {
            menu.addItem(disabled("Closed"))
            for c in closed { menu.addItem(action(c.name, #selector(openClient(_:)), c.name)) }
            menu.addItem(.separator())
        }
        if clients.isEmpty && lastError == nil {
            menu.addItem(disabled("No workspaces yet. In a terminal: airlock new <client>"))
            menu.addItem(.separator())
        }
        menu.addItem(action("Quit airlock menu bar", #selector(quit), nil))
    }

    func disabled(_ title: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    func action(_ title: String, _ sel: Selector, _ client: String?) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: "")
        i.target = self
        i.representedObject = client
        return i
    }

    func client(of sender: NSMenuItem) -> String? {
        guard let n = sender.representedObject as? String, isValidClientName(n) else { return nil }
        return n
    }

    @objc func openClient(_ sender: NSMenuItem) {
        guard let n = client(of: sender) else { return }
        runAirlock(["open", n]) { [weak self] status, text in
            if status != 0 { notify("Could not open \(n): \(shortMessage(text))") }
            self?.refresh()
        }
    }

    @objc func closeClient(_ sender: NSMenuItem) {
        guard let n = client(of: sender) else { return }
        runAirlock(["close", n]) { [weak self] status, text in
            if status != 0 { notify("\(n) is still open: \(shortMessage(text)) In a terminal: airlock close -f \(n)") }
            self?.refresh()
        }
    }

    @objc func hoursToday(_ sender: NSMenuItem) {
        guard let n = client(of: sender) else { return }
        runAirlock(["time", n, "today"]) { _, text in notify("\(n): \(shortMessage(text))") }
    }

    @objc func lockAll() {
        runAirlock(["close", "--all"]) { [weak self] status, text in
            notify(status == 0 ? "All workspaces locked" : "Not all could be locked: \(shortMessage(text)) In a terminal: airlock close -f -a")
            self?.refresh()
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}

let app = NSApplication.shared
let delegate = MenuBar()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()

/// The airlock lock with the shell prompt cut out of its body, as in the logo
/// (docs/assets/logo.svg), in one colour: a template image macOS paints to
/// match the menu bar. `open` lifts the shackle. Drawn in the logo's
/// coordinates (viewBox 200 130 624 700, y turned upwards).
func lockGlyph(open: Bool, height: CGFloat = 18) -> NSImage {
    let size = NSSize(width: (height * 624 / 700).rounded(), height: height)
    let img = NSImage(size: size, flipped: false) { rect in
        let t = NSAffineTransform()
        t.scaleX(by: rect.width / 624, yBy: rect.height / 700)
        t.translateX(by: -200, yBy: -130)
        t.concat()
        NSColor.black.set()
        let top: CGFloat = open ? 663 : 593
        let shackle = NSBezierPath()
        shackle.move(to: NSPoint(x: 389.5, y: 490))
        shackle.line(to: NSPoint(x: 389.5, y: top))
        shackle.appendArc(withCenter: NSPoint(x: 512, y: top), radius: 122.5, startAngle: 180, endAngle: 0, clockwise: true)
        shackle.line(to: NSPoint(x: 634.5, y: open ? 620 : 490))
        shackle.lineWidth = 72
        shackle.stroke()
        NSBezierPath(roundedRect: NSRect(x: 264.5, y: 150.5, width: 495, height: 365), xRadius: 60, yRadius: 60).fill()
        NSGraphicsContext.current?.compositingOperation = .destinationOut
        let chevron = NSBezierPath()
        chevron.move(to: NSPoint(x: 372, y: 408))
        chevron.line(to: NSPoint(x: 467, y: 340.5))
        chevron.line(to: NSPoint(x: 372, y: 265.5))
        chevron.lineWidth = 56
        chevron.lineCapStyle = .round
        chevron.lineJoinStyle = .round
        chevron.stroke()
        NSBezierPath(roundedRect: NSRect(x: 502, y: 248, width: 150, height: 50), xRadius: 25, yRadius: 25).fill()
        return true
    }
    img.isTemplate = true
    img.accessibilityDescription = open ? "airlock: workspaces open" : "airlock: all locked"
    return img
}
