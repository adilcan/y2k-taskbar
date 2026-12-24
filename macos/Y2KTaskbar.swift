// Y2K Taskbar for macOS: a glossy bar at the bottom of the screen, drawn by one small app.
// It has no power, sleep or log-out action. Two switches in its right-click menu, both off by default, hide the
// Dock and the menu bar. "Switch to normal macOS" and quitting put both back, and the windows it made shorter.
// Settings: ~/.config/y2k-taskbar/macos.json (written by the app; right-click the bar).
import AppKit
import Combine
import IOKit.ps
import ServiceManagement
import SwiftUI

let barHeight: CGFloat = 40

// MARK: - settings

struct Settings: Codable {
    var bar = ["#2455a8", "#14306e"], start = ["#45ad45", "#24792a"], tray = ["#2e74cc", "#1a50a0"]
    var text = "start"
    var pins: [String] = []                    // bundle ids; "|" is a separator
    var aliases: [String: String] = [:]        // running bundle id -> the pinned app it belongs to
    var menu: [String]?                        // start menu colors; none: the bar's
    var trayIcons: Bool?                       // show the menu bar's icons in the tray (needs Accessibility)
    var trayHidden: [String]?                  // tray icons the user removed
    var trayMore: [String]?                    // tray icons kept behind the ^
    var hideDock: Bool?, dockWas: DockState?   // dockWas and menuBarWas: what to put back on quit
    var hideMenuBar: Bool?, menuBarWas: Bool?
    var off: Bool?                             // normal macOS for now: only a menu bar icon to come back
    var menuColors: [String] { menu ?? bar }
}

let presets: [(String, [String], [String], [String])] = [
    ("Default", ["#2455a8", "#14306e"], ["#45ad45", "#24792a"], ["#2e74cc", "#1a50a0"]),
    ("Lotus", ["#1d2b4a", "#0d1526"], ["#c061cb", "#62a0ea"], ["#2a3b60", "#18233d"]),
    ("Night", ["#1d2b4a", "#0d1526"], ["#3f9a4a", "#226b2c"], ["#2a3b60", "#18233d"]),
    ("Moss", ["#6f7d45", "#4a5629"], ["#4aa84a", "#2b7a2b"], ["#87955a", "#5f6c37"]),
    ("Graphite", ["#4a4f58", "#25282d"], ["#5a8fd8", "#2f5fa8"], ["#5c626d", "#3a3e45"]),
    ("Plum", ["#5a2d6e", "#2f1640"], ["#45ad45", "#24792a"], ["#7a4592", "#4a2560"]),
    ("Crimson", ["#8f2330", "#4c0f17"], ["#45ad45", "#24792a"], ["#a83443", "#6a1a24"]),
]

func rgb(_ hex: String) -> [Double] {
    let v = UInt32(hex.dropFirst(), radix: 16) ?? 0
    return [Double(v >> 16 & 255) / 255, Double(v >> 8 & 255) / 255, Double(v & 255) / 255]
}

/// t > 0 mixes with white, t < 0 with black.
func color(_ hex: String, _ t: Double = 0) -> Color {
    let c = rgb(hex).map { t >= 0 ? $0 + (1 - $0) * t : $0 * (1 + t) }
    return Color(.sRGB, red: c[0], green: c[1], blue: c[2])
}

func hex(_ c: Color) -> String {
    let n = NSColor(c).usingColorSpace(.sRGB) ?? .black
    return String(format: "#%02x%02x%02x", Int((n.redComponent * 255).rounded()),
                  Int((n.greenComponent * 255).rounded()), Int((n.blueComponent * 255).rounded()))
}

/// Black or white, whichever reads better on these colors.
func ink(_ c: [String]) -> Color {
    let l = c.map { h -> Double in let v = rgb(h); return 0.299 * v[0] + 0.587 * v[1] + 0.114 * v[2] }
    return l.reduce(0, +) / Double(c.count) > 0.6 ? .black : .white
}

func gradient(_ c: [String], _ t: Double = 0) -> LinearGradient {
    LinearGradient(colors: [color(c[0], t), color(c[1], t)], startPoint: .top, endPoint: .bottom)
}

// MARK: - macOS Dock and menu bar

struct DockState: Codable { var size: Float, autohide: Bool }

/// The Dock cannot be switched off. At its smallest size it is 40 pt high, so the bar, one level above it, covers it.
/// These calls act on the running Dock; it is never restarted.
enum Mac {
    private static let lib = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_NOW)
    private static func fn<T>(_ name: String, _ type: T.Type) -> T? { dlsym(lib, name).map { unsafeBitCast($0, to: type) } }
    private static let getSize = fn("CoreDockGetTileSize", (@convention(c) () -> Float).self)
    private static let setSize = fn("CoreDockSetTileSize", (@convention(c) (Float) -> Void).self)
    private static let getHide = fn("CoreDockGetAutoHideEnabled", (@convention(c) () -> Bool).self)
    private static let setHide = fn("CoreDockSetAutoHideEnabled", (@convention(c) (Bool) -> Void).self)

    static var dock: DockState? {
        get { if let s = getSize, let h = getHide { return DockState(size: s(), autohide: h()) } else { return nil } }
        set {
            guard let v = newValue, let setSize, let setHide else { return }
            setSize(v.size)
            usleep(200_000)
            setHide(false)                     // after a resize the Dock stays out until auto-hide is switched on again
            if v.autohide { usleep(300_000); setHide(true) }
        }
    }

    static var menuBarHidden: Bool {
        get { CFPreferencesCopyValue("_HIHideMenuBar" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? Bool ?? false }
        set {
            CFPreferencesSetValue("_HIHideMenuBar" as CFString, newValue as CFBoolean, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            DistributedNotificationCenter.default().postNotificationName(.init("AppleInterfaceMenuBarHidingChangedNotification"), object: nil, userInfo: nil, deliverImmediately: true)
        }
    }
}

// MARK: - other apps' menus and windows (Accessibility)

enum AX {
    static func attr(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    static func element(_ e: AXUIElement, _ key: String) -> AXUIElement? {
        guard let v = attr(e, key), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }
    static func kids(_ e: AXUIElement) -> [AXUIElement] { attr(e, "AXChildren") as? [AXUIElement] ?? [] }
    static func text(_ e: AXUIElement, _ key: String) -> String { attr(e, key) as? String ?? "" }
    static func app(_ pid: pid_t) -> AXUIElement {
        let e = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(e, 0.5)
        return e
    }
    /// Screen coordinates with the origin at the top left of the main screen.
    static func frame(_ e: AXUIElement) -> CGRect? {
        guard let p = attr(e, "AXPosition"), let z = attr(e, "AXSize"), CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(z) == AXValueGetTypeID() else { return nil }
        var r = CGRect.zero
        AXValueGetValue(p as! AXValue, .cgPoint, &r.origin)
        AXValueGetValue(z as! AXValue, .cgSize, &r.size)
        return r
    }
    static func move(_ e: AXUIElement, _ p: CGPoint) { var p = p; AXUIElementSetAttributeValue(e, "AXPosition" as CFString, AXValueCreate(.cgPoint, &p)!) }
    static func resize(_ e: AXUIElement, _ z: CGSize) { var z = z; AXUIElementSetAttributeValue(e, "AXSize" as CFString, AXValueCreate(.cgSize, &z)!) }
    @discardableResult static func act(_ e: AXUIElement, _ action: String) -> Bool { AXUIElementPerformAction(e, action as CFString) == .success }
}

/// A copy of another app's menu, shown as our own menu above the bar. Choosing an item presses the original.
struct MenuNode {
    var title: String, enabled: Bool, checked: Bool, element: AXUIElement, path: [Int], children: [MenuNode]

    static func menu(of e: AXUIElement) -> AXUIElement? { AX.kids(e).first { AX.text($0, "AXRole") == "AXMenu" } }

    static func read(_ menu: AXUIElement, _ path: [Int] = []) -> [MenuNode] {
        AX.kids(menu).enumerated().map { i, e in
            var lines = AX.text(e, "AXTitle").split(separator: "\n").map(String.init)
            if lines.count == 2, lines[0] == lines[1] { lines.removeLast() }
            let here = path + [i], sub = path.count < 4 ? MenuNode.menu(of: e) : nil
            return MenuNode(title: lines.joined(separator: "  "), enabled: AX.attr(e, "AXEnabled") as? Bool ?? false,
                            checked: !AX.text(e, "AXMenuItemMarkChar").isEmpty, element: e, path: here, children: sub.map { read($0, here) } ?? [])
        }
    }
}

final class MirrorMenu: NSMenu {
    private var pick: ((MenuNode) -> Void)!
    convenience init(_ nodes: [MenuNode], _ pick: @escaping (MenuNode) -> Void) {
        self.init(title: "")
        self.pick = pick
        autoenablesItems = false
        for n in nodes {
            if n.title.isEmpty {
                if let l = items.last, !l.isSeparatorItem { addItem(.separator()) }
                continue
            }
            let i = NSMenuItem(title: n.title, action: #selector(chosen(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = n
            i.isEnabled = n.enabled
            i.state = n.checked ? .on : .off
            if !n.children.isEmpty { i.submenu = MirrorMenu(n.children, pick) }
            addItem(i)
        }
        if let l = items.last, l.isSeparatorItem { removeItem(l) }
    }
    @objc private func chosen(_ i: NSMenuItem) { if let n = i.representedObject as? MenuNode { pick(n) } }

    func show(_ x: CGFloat) {
        guard let f = NSScreen.screens.first?.frame, !items.isEmpty else { return }
        popUp(positioning: nil, at: NSPoint(x: min(max(f.minX + 4, x - size.width / 2), f.maxX - size.width - 4), y: f.minY + barHeight + 4 + size.height), in: nil)
    }
}

/// macOS does not know about the bar, so windows tile down to the screen's edge. This ends them at the bar instead.
final class Fitter {
    private var watched: [pid_t: AXObserver] = [:], pending: [AXUIElement: DispatchWorkItem] = [:]
    private var done: [AXUIElement: (before: CGRect, after: CGRect)] = [:]      // only used on the queue
    private let queue = DispatchQueue(label: "fit")
    private(set) var on = false

    func start() {
        on = true
        sync()
    }

    func sync() {                              // called whenever apps start or quit
        guard on, AXIsProcessTrusted() else { return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        let pids = Set(apps.map(\.processIdentifier))
        for (p, o) in watched where !pids.contains(p) { drop(o); watched[p] = nil }
        for p in pids where watched[p] == nil && p != getpid() {
            var made: AXObserver?
            guard AXObserverCreate(p, { _, e, _, me in Unmanaged<Fitter>.fromOpaque(me!).takeUnretainedValue().soon(e) }, &made) == .success, let o = made else { continue }
            let e = AX.app(p), me = Unmanaged.passUnretained(self).toOpaque()
            var ok = false
            for n in [kAXWindowMovedNotification, kAXWindowResizedNotification, kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXWindowDeminiaturizedNotification] {
                if AXObserverAddNotification(o, e, n as CFString, me) == .success { ok = true }
            }
            guard ok else { continue }         // still starting: the next sync tries again
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes)
            watched[p] = o
            queue.async { for w in AX.attr(e, "AXWindows") as? [AXUIElement] ?? [] { DispatchQueue.main.async { self.soon(w) } } }
        }
    }

    /// Not every change is announced, around sleep for example: look at all windows again.
    func rescan() {
        guard on else { return }
        sync()
        for p in watched.keys {
            queue.async { for w in AX.attr(AX.app(p), "AXWindows") as? [AXUIElement] ?? [] { DispatchQueue.main.async { self.soon(w) } } }
        }
    }

    private func drop(_ o: AXObserver) { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(o), .commonModes) }

    private func soon(_ w: AXUIElement) {      // wait until the window has settled and the mouse button is up
        guard on else { return }
        pending[w]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.on else { return }
            if NSEvent.pressedMouseButtons != 0 { self.soon(w); return }
            self.pending[w] = nil
            guard let s = NSScreen.screens.first else { return }
            let size = s.frame, top = s.frame.maxY - s.visibleFrame.maxY
            self.queue.async { self.fit(w, size, top) }
        }
        pending[w] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
    }

    private func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private func put(_ w: AXUIElement, _ r: CGRect) {
        for _ in 0..<3 {                       // some toolkits (GTK) take back the first new size a moment later
            AX.move(w, r.origin)
            AX.resize(w, r.size)
            usleep(200_000)
            guard let g = AX.frame(w), abs(g.minY - r.minY) > 1 || g.maxY > r.maxY + 1 || g.height < r.height - 30 else { return }
        }
    }

    private func fit(_ w: AXUIElement, _ screen: CGRect, _ top: CGFloat) {
        AXUIElementSetMessagingTimeout(w, 0.5)
        guard AX.text(w, "AXSubrole") == "AXStandardWindow", AX.attr(w, "AXFullScreen") as? Bool != true, AX.attr(w, "AXMinimized") as? Bool != true,
              let f = AX.frame(w), f.midX > 0, f.midX < screen.width else { return }
        let floor = screen.height - barHeight
        // Further down than the screen's edge means the user pushed it there.
        guard f.maxY > floor - 2, f.maxY <= screen.height + 2, f.minY >= 0 else { return }
        // GTK shortens its windows by a title bar at the top when the screen layout changes: close that gap too.
        let gap = f.minY > top + 1 && f.minY < top + 45
        guard gap || f.maxY > floor + 1 else { return }
        if let d = done[w], same(d.after, f) { return }                         // this window cannot do better
        let y = gap ? top : f.minY
        if floor - y >= 200 { put(w, CGRect(x: f.minX, y: y, width: f.width, height: floor - y)) }
        if let g = AX.frame(w), g.maxY > floor + 1 { AX.move(w, CGPoint(x: g.minX, y: max(0, floor - g.height))) }
        if let g = AX.frame(w) { done[w] = (CGRect(x: f.minX, y: y, width: f.width, height: max(f.maxY, gap ? screen.height : 0) - y), g) }
    }

    func stop() {                              // windows nobody touched since get their old size back
        on = false
        pending.values.forEach { $0.cancel() }
        pending = [:]
        watched.values.forEach(drop)
        watched = [:]
        queue.sync {
            for (w, d) in done { if let f = AX.frame(w), same(f, d.after) { put(w, d.before) } }
            done = [:]
        }
    }
}

// MARK: - menu bar icons

struct TrayItem: Identifiable {
    var id: String
    var name: String
    var symbol: String?                        // SF symbol; none: the app's icon
    var icon: NSImage?
    var x: Double
    var pid: pid_t
    var element: AXUIElement
}

enum Extras {
    static let symbols = ["com.apple.menuextra.wifi": "wifi", "com.apple.menuextra.focusmode": "moon.fill",
                          "com.apple.menuextra.controlcenter": "switch.2", "com.apple.menuextra.sound": "speaker.wave.2.fill",
                          "com.apple.menuextra.bluetooth": "dot.radiowaves.left.and.right", "com.apple.menuextra.battery": "battery.100percent",
                          "com.apple.menuextra.clock": "clock", "com.apple.menuextra.now-playing": "play.circle.fill",
                          "com.apple.menuextra.screenmirroring": "rectangle.on.rectangle", "com.apple.menuextra.display": "sun.max.fill",
                          "com.apple.Spotlight": "magnifyingglass", "com.apple.TextInputMenuAgent": "keyboard", "com.apple.Siri": "waveform"]
    static let clock = "com.apple.menuextra.clock", battery = "com.apple.menuextra.battery"

    static func read(_ apps: [NSRunningApplication]) -> [TrayItem] {             // off the main thread: asks every app
        var out: [TrayItem] = []
        for a in apps where a.processIdentifier != getpid() {
            let e = AXUIElementCreateApplication(a.processIdentifier)
            AXUIElementSetMessagingTimeout(e, 0.3)
            guard let bundle = a.bundleIdentifier, let bar = AX.element(e, "AXExtrasMenuBar") else { continue }
            for (n, item) in AX.kids(bar).enumerated() {
                let ident = AX.attr(item, "AXIdentifier") as? String
                let system = bundle == "com.apple.controlcenter"
                if system && ident == nil { continue }                          // copies of other apps' items
                let words = [AX.text(item, "AXDescription"), AX.text(item, "AXTitle")].first { !$0.isEmpty }
                let id = system ? ident! : n == 0 ? bundle : "\(bundle)#\(n)"
                let symbol = symbols[id] ?? (system ? "circle.grid.2x2" : nil)
                out.append(TrayItem(id: id, name: symbol != nil ? words ?? a.localizedName ?? id : a.localizedName ?? id,
                                    symbol: symbol, icon: a.icon, x: Double(AX.frame(item)?.minX ?? 0), pid: a.processIdentifier, element: item))
            }
        }
        return out.sorted { $0.x < $1.x }
    }
}

// MARK: - model

struct Entry: Identifiable {
    var id: String
    var bundle: String
    var name = ""
    var icon: NSImage?
    var url: URL?
    var app: NSRunningApplication?
    var pinned = false
    var slot = -1                              // index in settings.pins
    var active = false
}

struct AppFile: Identifiable {
    var id: String { url.path }
    var name: String
    var url: URL
    var shown = ""                             // the name in the user's language
    func matches(_ q: String, _ o: String.CompareOptions = []) -> Bool {
        [name, shown].contains { $0.range(of: q, options: o.union([.caseInsensitive, .diacriticInsensitive])) != nil }
    }
}

final class Model: ObservableObject {
    static let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/y2k-taskbar/macos.json")
    @Published var set = Settings() { didSet { save() } }
    @Published var entries: [Entry] = []
    @Published var now = Date()
    @Published var battery: (Int, Bool)?
    @Published var menuOpen = false
    @Published var query = ""
    @Published var apps: [AppFile] = []
    @Published var tray: [TrayItem] = []
    @Published var moreOpen = false
    var moreX: CGFloat = 0                     // middle of the ^
    var hidden: [NSRunningApplication] = []
    @Published var drag: (id: String, dx: CGFloat)?
    var apply: () -> Void = {}                 // set by the delegate: brings Dock, menu bar, windows and bar in line with the settings
    let fitter = Fitter()
    private var reading = false, trust: Timer?
    var user = NSFullUserName()
    private var loaded = false, watch: NSKeyValueObservation?, timer: Timer?

    /// Made-up content for a clean picture: Apple's own apps, no real user, settings or running apps. Saves nothing.
    init(demo: String) {
        let p = presets.first { $0.0 == demo } ?? presets[0]
        (set.bar, set.start, set.tray, set.text, user) = (p.1, p.2, p.3, "macos", "Y2K User")
        now = Calendar.current.date(from: DateComponents(year: 2000, month: 1, day: 1, hour: 9, minute: 41))!
        battery = (100, true)
        let icon = { (path: String) in NSWorkspace.shared.icon(forFile: path) }
        let names = ["/System/Library/CoreServices/Finder", "|", "Mail", "Calendar", "Notes", "|", "Music", "Photos", "|", "Utilities/Terminal", "Calculator"]
        for (i, n) in names.enumerated() {
            let path = (n.hasPrefix("/") ? n : "/System/Applications/" + n) + ".app"
            entries.append(n == "|" ? Entry(id: "\(i)", bundle: n) : Entry(id: "\(i)", bundle: n, icon: icon(path), app: [0, 4, 9].contains(i) ? .current : nil, active: i == 4))
        }
        let me = AXUIElementCreateApplication(getpid())
        tray = ["moon.fill", "wifi", "magnifyingglass", "switch.2"].enumerated().map { TrayItem(id: $1, name: $1, symbol: $1, x: Double($0), pid: 0, element: me) }
        apps = ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Applications")) ?? []).filter { $0.hasSuffix(".app") }.sorted()
            .map { AppFile(name: String($0.dropLast(4)), url: URL(fileURLWithPath: "/System/Applications/" + $0)) }
    }

    var atLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do { if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { NSLog("y2k-taskbar: open at login: \(error.localizedDescription)") }
            objectWillChange.send()
        }
    }

    init() {
        if let d = try? Data(contentsOf: Model.file) {
            if let s = try? JSONDecoder().decode(Settings.self, from: d), s.bar.count == 2, s.start.count == 2, s.tray.count == 2 {
                set = s
                loaded = true
            } else {                           // unreadable: run on defaults, never overwrite the file
                NSLog("y2k-taskbar: cannot read \(Model.file.path), using defaults without saving")
            }
        } else {
            set.pins = ["com.apple.finder", "|", "com.googlecode.iterm2", "com.google.Chrome", "com.anthropic.claudefordesktop"]
                .filter { $0 == "|" || NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }
            loaded = true
            save()
        }
        let ws = NSWorkspace.shared
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification,
                  NSWorkspace.didTerminateApplicationNotification] {
            ws.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
        }
        for n in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            ws.notificationCenter.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in self?.fitter.rescan() }
        }
        for (c, n) in [(ws.notificationCenter, NSWorkspace.screensDidWakeNotification), (DistributedNotificationCenter.default(), .init("com.apple.screenIsUnlocked"))] {
            c.addObserver(forName: n, object: nil, queue: .main) { [weak self] _ in      // macOS may still be moving windows
                for s in [1.0, 5] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { self?.fitter.rescan() } }
            }
        }
        watch = ws.observe(\.runningApplications) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refresh() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.readTray(); self?.fitter.sync() }          // a new app needs a moment
        }
        tick()
        refresh()
    }

    func save() {
        guard loaded else { return }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? FileManager.default.createDirectory(at: Model.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? e.encode(set).write(to: Model.file, options: .atomic)
    }

    func tick() {                              // once a minute, on the minute
        now = Date()
        battery = Model.readBattery()
        readTray()
        fitter.rescan()
        let next = 60 - now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60) + 0.05
        timer = Timer.scheduledTimer(withTimeInterval: next, repeats: false) { [weak self] _ in self?.tick() }
        timer?.tolerance = 0.5
    }

    static func readBattery() -> (Int, Bool)? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        for s in IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef] {
            if let d = IOPSGetPowerSourceDescription(info, s)?.takeUnretainedValue() as? [String: Any],
               d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType, let c = d[kIOPSCurrentCapacityKey] as? Int {
                return (c, d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue)
            }
        }
        return nil
    }

    func refresh() {
        let ws = NSWorkspace.shared, front = ws.frontmostApplication?.processIdentifier
        var left = ws.runningApplications.filter { $0.activationPolicy == .regular && !$0.isTerminated }
        func key(_ a: NSRunningApplication) -> String {
            let b = a.bundleIdentifier ?? "pid-\(a.processIdentifier)"
            return set.aliases[b] ?? b
        }
        var out: [Entry] = [], seps = 0
        for (i, p) in set.pins.enumerated() {
            if p == "|" { seps += 1; out.append(Entry(id: "sep-\(seps)", bundle: p, pinned: true, slot: i)); continue }
            guard let url = ws.urlForApplication(withBundleIdentifier: p) else { continue }
            let mine = left.filter { key($0) == p }
            left.removeAll { key($0) == p }
            let app = mine.first { $0.processIdentifier == front } ?? mine.first
            out.append(Entry(id: "pin-\(p)", bundle: p, name: url.deletingPathExtension().lastPathComponent,
                             icon: ws.icon(forFile: url.path), url: url, app: app, pinned: true, slot: i,
                             active: app != nil && app?.processIdentifier == front))
        }
        for a in left.sorted(by: { ($0.launchDate ?? .distantPast) < ($1.launchDate ?? .distantPast) }) {
            out.append(Entry(id: "pid-\(a.processIdentifier)", bundle: key(a), name: a.localizedName ?? "?", icon: a.icon,
                             url: a.bundleURL, app: a, active: a.processIdentifier == front))
        }
        entries = out
    }

    func readTray() {
        guard set.trayIcons == true, AXIsProcessTrusted() else { if !tray.isEmpty { tray = [] }; return }
        guard !reading else { return }
        reading = true
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy != .prohibited }
        DispatchQueue.global(qos: .utility).async {
            let t = Extras.read(apps)
            DispatchQueue.main.async { self.reading = false; self.tray = t }
        }
    }

    /// Asks macOS for the Accessibility permission if it is missing, then waits for the user to give it.
    func startTray() {
        trust?.invalidate()
        guard set.trayIcons == true else { tray = []; return }
        if AXIsProcessTrusted() { readTray(); return }
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        trust = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] t in
            if AXIsProcessTrusted() { t.invalidate(); self?.readTray(); self?.apply() }
        }
    }

    /// Opens the item's menu above the bar. Items without a readable menu open their own way, where macOS puts them.
    func press(_ id: String) {
        menuOpen = false
        moreOpen = false
        guard let t = tray.first(where: { $0.id == id }) else { return }
        let e = t.element, x = NSEvent.mouseLocation.x, screen = NSScreen.screens.first?.frame ?? .zero
        DispatchQueue.global(qos: .userInitiated).async {
            if let m = MenuNode.menu(of: e) {
                let nodes = MenuNode.read(m)
                if !nodes.isEmpty { self.show(nodes, x, e); return }
            }
            DispatchQueue.global(qos: .userInitiated).async { AX.act(e, kAXPressAction) }          // blocks while a menu is open
            if id == Extras.clock { return }                                    // Notification Center has its own place
            let app = AX.app(t.pid), panel = id.hasPrefix("com.apple.menuextra.")
            for _ in 0..<50 {
                usleep(20_000)
                if panel, let w = (AX.attr(app, "AXWindows") as? [AXUIElement])?.first {
                    for wait in [0, 200_000, 500_000] as [UInt32] { usleep(wait); Model.dropPanel(w, x, screen) }      // it may still grow
                    return
                }
                if let m = MenuNode.menu(of: e) {                               // built only when opened: read it, close it, show ours
                    let nodes = MenuNode.read(m)
                    AX.act(m, kAXCancelAction)
                    self.show(nodes, x, e)
                    return
                }
            }
        }
    }

    /// Control Center's panels sit at the top of a tall clear window; move it so that the visible part ends above the bar.
    static func dropPanel(_ w: AXUIElement, _ x: CGFloat, _ screen: CGRect) {
        guard let f = AX.frame(w), let g = AX.kids(w).first else { return }
        let parts = AX.kids(g).compactMap(AX.frame).filter { $0.width > 1 && $0.height > 1 && $0.height < f.height - 1 }
        guard var c = parts.first else { return }
        for p in parts { c = c.union(p) }
        c = c.insetBy(dx: -14, dy: -14)
        let left = min(max(8, x - screen.minX - c.width / 2), screen.width - 8 - c.width)
        AX.move(w, CGPoint(x: f.minX + left - c.minX, y: f.minY + screen.height - barHeight - 8 - c.maxY))
    }

    private func show(_ nodes: [MenuNode], _ x: CGFloat, _ opener: AXUIElement) {
        DispatchQueue.main.async {
            MirrorMenu(nodes) { n in
                DispatchQueue.global(qos: .userInitiated).async {
                    if AX.act(n.element, kAXPressAction) { return }
                    DispatchQueue.global(qos: .userInitiated).async { AX.act(opener, kAXPressAction) }     // gone with the closed menu: open it and find it again
                    for _ in 0..<50 {
                        usleep(20_000)
                        guard var m = MenuNode.menu(of: opener) else { continue }
                        for (k, i) in n.path.enumerated() {
                            let kids = AX.kids(m)
                            guard kids.indices.contains(i) else { break }
                            if k == n.path.count - 1 { AX.act(kids[i], kAXPressAction); return }
                            guard let next = MenuNode.menu(of: kids[i]) else { break }
                            m = next
                        }
                        AX.act(m, kAXCancelAction)
                        return
                    }
                }
            }.show(x)
        }
    }

    func appMenu(_ a: NSRunningApplication) {  // File, Edit and so on, without the Apple menu
        let x = NSEvent.mouseLocation.x
        DispatchQueue.global(qos: .userInitiated).async {
            guard let bar = AX.element(AX.app(a.processIdentifier), "AXMenuBar") else { return }
            let nodes = Array(MenuNode.read(bar).dropFirst())
            DispatchQueue.main.async {
                MirrorMenu(nodes) { n in
                    a.activate()
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) { AX.act(n.element, kAXPressAction) }
                }.show(x)
            }
        }
    }

    // Dragging: the others make room while the icon follows the pointer.
    func width(_ e: Entry) -> CGFloat { e.bundle == "|" ? 12 : 44 }
    func shift(_ id: String) -> CGFloat {
        guard let d = drag, let i = entries.firstIndex(where: { $0.id == d.id }), let j = entries.firstIndex(where: { $0.id == id }) else { return 0 }
        if i == j { return d.dx }
        var left: CGFloat = 0, mid: [CGFloat] = []
        for e in entries { mid.append(left + width(e) / 2); left += width(e) }
        let at = mid[i] + d.dx
        return j > i && at > mid[j] ? -width(entries[i]) : j < i && at < mid[j] ? width(entries[i]) : 0
    }

    func dropped() {                           // an app that is not pinned becomes pinned when dropped among the pins
        guard let d = drag, let i = entries.firstIndex(where: { $0.id == d.id }) else { drag = nil; return }
        let to = i + entries.indices.reduce(0) { n, j in
            let s = j == i ? 0 : shift(entries[j].id)
            return n + (s < 0 ? 1 : s > 0 ? -1 : 0)
        }
        let e = entries[i], next = (to > i ? entries[(to + 1)...] : entries[to...]).first { $0.pinned && $0.id != e.id }
        drag = nil
        guard to != i, e.pinned || next != nil else { return }
        var pins = set.pins, at = next?.slot ?? pins.count
        if e.pinned { pins.remove(at: e.slot); if at > e.slot { at -= 1 } }
        pins.insert(e.bundle, at: at)
        set.pins = pins
        refresh()
    }

    var trayKept: [TrayItem] {
        tray.filter { $0.id != Extras.clock && $0.id != Extras.battery && set.trayHidden?.contains($0.id) != true }
    }
    var trayShown: [TrayItem] { trayKept.filter { set.trayMore?.contains($0.id) != true } }
    var trayMore: [TrayItem] { trayKept.filter { set.trayMore?.contains($0.id) == true } }

    func tuck(_ id: String, _ away: Bool) {
        moreOpen = false
        set.trayMore = (set.trayMore ?? []).filter { $0 != id } + (away ? [id] : [])
    }

    var on: Bool { self.set.off != true }
    var hasNotch: Bool { (NSScreen.screens.first?.safeAreaInsets.top ?? 0) > 0 }

    func toggle() { menuOpen = false; moreOpen = false; set.off = on; apply() }

    func applyDock() {
        if on, set.hideDock == true {
            if set.dockWas == nil { set.dockWas = Mac.dock }
            if set.dockWas != nil { Mac.dock = DockState(size: 0, autohide: true) }
        } else if let was = set.dockWas { Mac.dock = was; set.dockWas = nil }
    }

    /// Beside a notch macOS keeps windows out of the menu bar's strip even when the bar is hidden, so there the strip is
    /// covered instead (see Delegate.apply) and this setting stays as it is.
    func applyMenuBar() {
        if on, set.hideMenuBar == true, !hasNotch {
            if set.menuBarWas == nil { set.menuBarWas = Mac.menuBarHidden }
            Mac.menuBarHidden = true
        } else if let was = set.menuBarWas { Mac.menuBarHidden = was; set.menuBarWas = nil }
    }

    func putBack() {                           // on quit; the switches stay on for the next start
        fitter.stop()
        if let was = set.dockWas { Mac.dock = was; set.dockWas = nil }
        if let was = set.menuBarWas { Mac.menuBarHidden = was; set.menuBarWas = nil }
    }

    func open(_ url: URL) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }

    func click(_ e: Entry) {
        menuOpen = false
        moreOpen = false
        if e.active, let a = e.app { a.hide(); return }
        if e.pinned || e.app == nil, let u = e.url { open(u) }          // like the Dock: also reopens a closed window
        else { e.app?.unhide(); e.app?.activate() }
    }

    func move(_ slot: Int, _ by: Int) {
        guard set.pins.indices.contains(slot), set.pins.indices.contains(slot + by) else { return }
        set.pins.swapAt(slot, slot + by)
        refresh()
    }

    func unpin(_ slot: Int) {
        guard set.pins.indices.contains(slot) else { return }
        set.pins.remove(at: slot)
        refresh()
    }

    func pin(_ bundle: String) { if bundle != "|", set.pins.contains(bundle) { return }; set.pins.append(bundle); refresh() }

    func showDesktop() {                       // hide every app; a second click brings those back
        if hidden.contains(where: { !$0.isTerminated && $0.isHidden }) {
            hidden.forEach { $0.unhide() }
            hidden = []
        } else {
            hidden = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && !$0.isHidden }
            hidden.forEach { $0.hide() }
        }
    }

    func loadApps() {
        DispatchQueue.global(qos: .utility).async {
            var seen = Set<String>(), out: [AppFile] = []
            let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser.path
            func add(_ path: String) {
                let name = String((path as NSString).lastPathComponent.dropLast(4))
                if seen.insert(name).inserted { out.append(AppFile(name: name, url: URL(fileURLWithPath: path), shown: fm.displayName(atPath: path))) }
            }
            func scan(_ dir: String, _ deeper: Bool) {
                for f in (try? fm.contentsOfDirectory(atPath: dir)) ?? [] where !f.hasPrefix(".") {
                    if f.hasSuffix(".app") { add(dir + "/" + f) } else if deeper { scan(dir + "/" + f, false) }
                }
            }
            add("/System/Library/CoreServices/Finder.app")
            for dir in ["/Applications", "/System/Applications", home + "/Applications", home + "/Games"] { scan(dir, true) }
            scan("/System/Library/CoreServices/Applications", false)
            out.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            DispatchQueue.main.async { self.apps = out }
        }
    }

    var found: [AppFile] {
        let q = query.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { return apps }
        let hits = apps.filter { $0.matches(q) }                               // names that start with the text come first
        return hits.filter { $0.matches(q, .anchored) } + hits.filter { !$0.matches(q, .anchored) }
    }
}

// MARK: - bar

struct Etched: View {
    var body: some View {
        HStack(spacing: 0) {
            Color.black.opacity(0.45).frame(width: 1)
            Color.white.opacity(0.28).frame(width: 1)
        }.frame(width: 2, height: 24).frame(width: 12, height: barHeight).contentShape(Rectangle())
    }
}

struct StartButton: View {
    @ObservedObject var m: Model
    @State private var over = false
    var body: some View {
        let shape = UnevenRoundedRectangle(bottomTrailingRadius: 16, topTrailingRadius: 16)
        Button { m.menuOpen.toggle() } label: {
            HStack(spacing: 7) {
                Image(systemName: "apple.logo").font(.system(size: 17))
                Text(m.set.text).font(.custom("DejaVu Sans Mono", size: 17))
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.6), radius: 1, x: 1, y: 1)
            .padding(.leading, 11).padding(.trailing, 16).frame(height: barHeight)
            .background {
                shape.fill(gradient(m.set.start, m.menuOpen ? -0.22 : over ? 0.12 : 0))
                shape.fill(LinearGradient(colors: [.white.opacity(m.menuOpen ? 0 : 0.42), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.2)))
                shape.stroke(color(m.set.start[1], -0.35), lineWidth: 1)
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain).onHover { over = $0 }.padding(.trailing, 8)
    }
}

struct AppButton: View {
    @ObservedObject var m: Model
    var e: Entry
    var tip: (String?, CGRect) -> Void
    @State private var over = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .bottom) {
                if e.active { Color.black.opacity(0.38) } else if over { Color.white.opacity(0.14) }
                Image(nsImage: e.icon ?? NSImage()).resizable().frame(width: 30, height: 30)
                    .opacity(e.app?.isHidden == true ? 0.55 : 1).frame(maxHeight: .infinity)
                if e.active { color("#9cc4ff").frame(height: 3) }
                else if e.app != nil { Circle().fill(color("#9cc4ff")).frame(width: 4, height: 4).padding(.bottom, 1) }
            }
            .frame(width: 44, height: barHeight)
            .contentShape(Rectangle())
            .onTapGesture { tip(nil, .zero); m.click(e) }
            .onHover { over = $0; tip($0 && m.drag == nil ? e.name : nil, g.frame(in: .global)) }
        }
        .frame(width: 44, height: barHeight)
        .contextMenu {
            if e.pinned { PinMenu(m: m, slot: e.slot) } else { Button("Pin to taskbar") { m.pin(e.bundle) } }
            if let a = e.app {
                Divider()
                Button("Menus (File, Edit…)") { m.appMenu(a) }
                Button(a.isHidden ? "Show" : "Hide") { if a.isHidden { a.unhide() } else { a.hide() } }
                if e.bundle != "com.apple.finder" { Button("Quit") { a.terminate() } }      // asks about unsaved work, like the Dock
            }
        }
    }
}

struct Draggable: ViewModifier {
    @ObservedObject var m: Model
    var id: String
    var tip: (String?, CGRect) -> Void
    func body(content: Content) -> some View {
        let mine = m.drag?.id == id
        content.offset(x: m.shift(id)).zIndex(mine ? 1 : 0)
            .animation(mine || m.drag == nil ? nil : .easeOut(duration: 0.12), value: m.shift(id))
            .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
                .onChanged { tip(nil, .zero); m.drag = (id, $0.translation.width) }
                .onEnded { _ in m.dropped() })
    }
}

struct PinMenu: View {
    var m: Model
    var slot: Int
    var body: some View {
        Button("Move left") { m.move(slot, -1) }
        Button("Move right") { m.move(slot, 1) }
        Button("Unpin") { m.unpin(slot) }
    }
}

struct TrayButton: View {
    @ObservedObject var m: Model
    var t: TrayItem
    var tip: (String?, CGRect) -> Void
    @State private var over = false
    var body: some View {
        GeometryReader { g in
            Group {
                if let s = t.symbol { Image(systemName: s).font(.system(size: 14)) }
                else { Image(nsImage: t.icon ?? NSImage()).resizable().frame(width: 18, height: 18) }
            }
            .frame(width: 26, height: barHeight).background(.white.opacity(over ? 0.16 : 0)).contentShape(Rectangle())
            .onTapGesture { tip(nil, .zero); m.press(t.id) }
            .onHover { over = $0; tip($0 ? t.name : nil, g.frame(in: .global)) }
        }
        .frame(width: 26, height: barHeight)
        .contextMenu {
            if m.set.trayMore?.contains(t.id) == true { Button("Show on the taskbar") { m.tuck(t.id, false) } }
            else { Button("Move behind ^") { m.tuck(t.id, true) } }
            Button("Remove from taskbar") { m.moreOpen = false; m.set.trayHidden = (m.set.trayHidden ?? []) + [t.id] }
            if m.set.trayHidden?.isEmpty == false { Button("Show removed icons") { m.set.trayHidden = nil } }
        }
    }
}

struct MoreButton: View {
    @ObservedObject var m: Model
    var tip: (String?, CGRect) -> Void
    @State private var over = false
    var body: some View {
        GeometryReader { g in
            Image(systemName: "chevron.up").font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: barHeight).background(.white.opacity(m.moreOpen ? 0.24 : over ? 0.16 : 0)).contentShape(Rectangle())
                .onTapGesture { tip(nil, .zero); m.moreX = g.frame(in: .global).midX; m.moreOpen.toggle() }
                .onHover { over = $0; tip($0 && !m.moreOpen ? "More icons" : nil, g.frame(in: .global)) }
        }
        .frame(width: 22, height: barHeight)
    }
}

/// The icons behind the ^, in rows of five.
struct MoreIcons: View {
    @ObservedObject var m: Model
    var tip: (String?, CGRect) -> Void
    var body: some View {
        let all = m.trayMore
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(stride(from: 0, to: all.count, by: 5)), id: \.self) { i in
                HStack(spacing: 6) { ForEach(all[i..<min(i + 5, all.count)]) { TrayButton(m: m, t: $0, tip: tip) } }
            }
        }
        .fixedSize().foregroundStyle(.white).padding(.horizontal, 8)
        .background { gradient(m.set.tray) }
        .border(.white.opacity(0.35))
    }
}

struct Tray: View {
    @ObservedObject var m: Model
    var tip: (String?, CGRect) -> Void
    var body: some View {
        HStack(spacing: 12) {
            if !m.trayKept.isEmpty {
                HStack(spacing: 0) {
                    if !m.trayMore.isEmpty { MoreButton(m: m, tip: tip) }
                    ForEach(m.trayShown) { TrayButton(m: m, t: $0, tip: tip) }
                }
            }
            if let (pct, ac) = m.battery {
                HStack(spacing: 4) {
                    Image(systemName: ac ? "battery.100percent.bolt" : pct > 60 ? "battery.75percent" : pct > 25 ? "battery.50percent" : "battery.25percent")
                    Text("\(pct)%")
                }.contentShape(Rectangle()).onTapGesture { m.press(Extras.battery) }
            }
            HStack(spacing: 12) {
                Text(m.now.formatted(.dateTime.day().month(.abbreviated)))
                Text(m.now.formatted(date: .omitted, time: .shortened)).fontWeight(.semibold)
            }.contentShape(Rectangle()).onTapGesture { m.press(Extras.clock) }
        }.fixedSize()
        .font(.system(size: 13)).monospacedDigit().foregroundStyle(.white)
        .padding(.horizontal, 14).frame(height: barHeight)
        .background {
            gradient(m.set.tray)
            LinearGradient(colors: [.white.opacity(0.2), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.18))
            HStack(spacing: 0) {
                color(m.set.tray[1], -0.4).frame(width: 1)
                LinearGradient(colors: [.black.opacity(0.3), .clear], startPoint: .leading, endPoint: .trailing).frame(width: 4)
                Spacer(minLength: 0)
            }
        }
    }
}

struct Bar: View {
    @ObservedObject var m: Model
    var tip: (String?, CGRect) -> Void
    var colors: () -> Void
    var body: some View {
        HStack(spacing: 0) {
            StartButton(m: m)
            HStack(spacing: 0) {
                ForEach(m.entries) { e in
                    Group {
                        if e.bundle == "|" { Etched().contextMenu { PinMenu(m: m, slot: e.slot) } }
                        else { AppButton(m: m, e: e, tip: tip) }
                    }.modifier(Draggable(m: m, id: e.id, tip: tip))
                }
            }.fixedSize().frame(maxWidth: .infinity, alignment: .leading).clipped()
            Tray(m: m, tip: tip)
            Rectangle().fill(gradient(m.set.bar, 0.12)).frame(width: 12)
                .overlay(alignment: .leading) { Color.white.opacity(0.35).frame(width: 1) }
                .contentShape(Rectangle()).onTapGesture { m.showDesktop() }
                .onHover { tip($0 ? "Show desktop" : nil, CGRect(x: 4000, y: 0, width: 0, height: 0)) }
        }
        .frame(height: barHeight)
        .background {
            gradient(m.set.bar)
            LinearGradient(colors: [.white.opacity(0.26), .clear], startPoint: .top, endPoint: .init(x: 0.5, y: 0.2))
            VStack { color(m.set.bar[0], 0.3).frame(height: 1); Spacer(minLength: 0) }
        }
        .contentShape(Rectangle())
        .contextMenu {
            Menu("Colors") {
                ForEach(presets, id: \.0) { p in
                    Button(p.0) { (m.set.bar, m.set.start, m.set.tray, m.set.menu) = (p.1, p.2, p.3, nil) }
                }
            }
            Button("Choose colors…") { colors() }
            Button("Add separator") { m.pin("|") }
            Divider()
            Toggle("Show menu bar icons here", isOn: Binding(get: { m.set.trayIcons == true }, set: { m.set.trayIcons = $0; m.startTray() }))
            if m.set.trayHidden?.isEmpty == false { Button("Show removed icons") { m.set.trayHidden = nil } }
            Toggle("Hide the menu bar", isOn: Binding(get: { m.set.hideMenuBar == true }, set: { m.set.hideMenuBar = $0; m.apply() }))
            Toggle("Hide the Dock", isOn: Binding(get: { m.set.hideDock == true }, set: { m.set.hideDock = $0; m.apply() }))
            Toggle("Open at login", isOn: Binding(get: { m.atLogin }, set: { m.atLogin = $0 }))
            Divider()
            Button("Switch to normal macOS") { m.toggle() }
            Button("Quit Y2K Taskbar") { NSApp.terminate(nil) }
        }
    }
}

// MARK: - start menu, colors

struct StartMenu: View {
    @ObservedObject var m: Model
    @FocusState private var focus: Bool
    @State private var over: String?
    func run(_ a: AppFile) { m.menuOpen = false; m.open(a.url) }
    var body: some View {
        let c = m.set.menuColors, text = ink(c), found = m.found
        let lit = over ?? (m.query.isEmpty ? nil : found.first?.id)              // Return opens the lit one
        VStack(spacing: 0) {
            HStack {
                Text(m.user).font(.system(size: 15, weight: .bold)).foregroundStyle(ink(m.set.start))
                    .shadow(color: .black.opacity(ink(m.set.start) == .white ? 0.6 : 0), radius: 1, x: 1, y: 1)
                Spacer()
                Button { m.toggle() } label: {
                    Label("Normal macOS", systemImage: "arrow.left.arrow.right").font(.system(size: 11, weight: .medium)).foregroundStyle(.white)
                        .padding(.horizontal, 9).padding(.vertical, 4).background(.black.opacity(0.35), in: Capsule())
                }.buttonStyle(.plain)
            }.padding(.horizontal, 14).frame(height: 44).background(gradient(m.set.start))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(found) { a in
                        HStack(spacing: 9) {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: a.url.path)).resizable().frame(width: 24, height: 24)
                            Text(a.name).font(.system(size: 13)).foregroundStyle(lit == a.id ? ink(m.set.start) : text)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10).frame(height: 32)
                        .background { if lit == a.id { gradient(m.set.start) } }.contentShape(Rectangle())
                        .onHover { if $0 { over = a.id } else if over == a.id { over = nil } }
                        .onTapGesture { run(a) }
                    }
                }.padding(.vertical, 4)
            }
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(text.opacity(0.6))
                TextField("", text: $m.query, prompt: Text("Search programs").foregroundStyle(text.opacity(0.5)))
                    .textFieldStyle(.plain).foregroundStyle(text).focused($focus)
                    .onSubmit { if let a = m.found.first { run(a) } }.onChange(of: m.query) { over = nil }
            }
            .padding(.horizontal, 8).frame(height: 26).background(text == .white ? .black.opacity(0.3) : .white.opacity(0.6)).border(text.opacity(0.25))
            .padding(9).background(text.opacity(0.06))
        }
        .background(gradient(c))
        .environment(\.colorScheme, text == .white ? .dark : .light)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7))
        .overlay(UnevenRoundedRectangle(topLeadingRadius: 7, topTrailingRadius: 7).stroke(color(c[0], 0.2)))
        .onAppear { focus = true }.onExitCommand { m.menuOpen = false }
    }
}

struct ColorsView: View {
    @ObservedObject var m: Model
    func well(_ label: String, _ path: WritableKeyPath<Settings, [String]>, _ i: Int) -> some View {
        ColorPicker(label, selection: Binding(get: { color(m.set[keyPath: path][i]) }, set: { m.set[keyPath: path][i] = hex($0) }),
                    supportsOpacity: false)
    }
    func menuWell(_ label: String, _ i: Int) -> some View {
        ColorPicker(label, selection: Binding(get: { color(m.set.menuColors[i]) },
                                              set: { var c = m.set.menuColors; c[i] = hex($0); m.set.menu = c }), supportsOpacity: false)
    }
    var body: some View {
        Form {
            Section("Bar") { well("Top", \.bar, 0); well("Bottom", \.bar, 1) }
            Section("Start button") { well("Top", \.start, 0); well("Bottom", \.start, 1); TextField("Text", text: $m.set.text) }
            Section("Start menu") { menuWell("Top", 0); menuWell("Bottom", 1) }
            Section("Clock and tray") { well("Top", \.tray, 0); well("Bottom", \.tray, 1) }
            Section("Presets") {
                LazyVGrid(columns: Array(repeating: GridItem(), count: 3)) {
                    ForEach(presets, id: \.0) { p in
                        Button { (m.set.bar, m.set.start, m.set.tray, m.set.menu) = (p.1, p.2, p.3, nil) } label: { Text(p.0).frame(maxWidth: .infinity) }
                    }
                }
            }
        }.formStyle(.grouped).frame(width: 380, height: 600)
    }
}

// MARK: - windows

final class Panel: NSPanel {
    var takesKeys = false
    override var canBecomeKey: Bool { takesKeys }
    init(_ level: Int) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        self.level = NSWindow.Level(level)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]      // the last: not over full-screen apps
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }
}

final class Host<V: View>: NSHostingView<V> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var safeAreaInsets: NSEdgeInsets { .init() }
}

final class Delegate: NSObject, NSApplicationDelegate {
    let m = Model()
    let over = Int(CGWindowLevelForKey(.dockWindow)) + 1                        // the Dock slides out behind the bar
    lazy var bar = Panel(over)
    lazy var menu = Panel(over)
    lazy var more = Panel(over)
    lazy var cover = Panel(Int(CGWindowLevelForKey(.statusWindow)) + 1)         // black strip over the menu bar beside a notch
    var statusItem: NSStatusItem?, tracking = false
    lazy var tipPanel = Panel(Int(CGWindowLevelForKey(.popUpMenuWindow)))
    var colorsWindow: NSWindow?, bag = Set<AnyCancellable>(), monitors: [Any] = [], tipWork: DispatchWorkItem?, term: DispatchSourceSignal?
    var screen: NSScreen { NSScreen.screens.first ?? NSScreen.main! }

    func applicationDidFinishLaunching(_ n: Notification) {
        bar.contentView = Host(rootView: Bar(m: m, tip: { [weak self] in self?.tip($0, $1) }, colors: { [weak self] in self?.showColors() }))
        bar.hasShadow = true
        cover.isOpaque = true
        cover.hasShadow = false
        cover.backgroundColor = .black
        m.apply = { [weak self] in self?.apply() }
        for (n, on) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            NotificationCenter.default.addObserver(forName: n, object: nil, queue: nil) { [weak self] _ in
                self?.tracking = on
                if on { self?.tip(nil, .zero) }
            }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.m.menuOpen = false
            self?.m.moreOpen = false
            self?.apply()
        }
        m.$menuOpen.removeDuplicates().dropFirst().sink { [weak self] on in self?.showMenu(on) }.store(in: &bag)
        m.$moreOpen.removeDuplicates().dropFirst().sink { [weak self] on in self?.showMore(on) }.store(in: &bag)
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            if self?.m.menuOpen == true { self?.m.menuOpen = false }
            if self?.m.moreOpen == true { self?.m.moreOpen = false }
        } as Any)
        m.loadApps()
        signal(SIGTERM, SIG_IGN)               // a plain kill also puts the Dock and the menu bar back
        term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term?.setEventHandler { NSApp.terminate(nil) }
        term?.resume()
        apply(dock: true)
        m.startTray()
    }

    func apply() { apply(dock: (m.on && m.set.hideDock == true) != (m.set.dockWas != nil)) }                // leave the Dock alone unless it has to change

    func apply(dock: Bool) {
        place()
        if m.on { bar.orderFrontRegardless() } else { tip(nil, .zero); bar.orderOut(nil) }
        if m.on, m.set.hideMenuBar == true, m.hasNotch { cover.orderFrontRegardless() } else { cover.orderOut(nil) }
        if dock { m.applyDock() }
        m.applyMenuBar()
        if m.on { m.fitter.start() } else if m.fitter.on { m.fitter.stop() }
        if m.on {
            if let s = statusItem { NSStatusBar.system.removeStatusItem(s); statusItem = nil }
        } else if statusItem == nil {
            let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            s.button?.image = NSImage(systemSymbolName: "dock.rectangle", accessibilityDescription: "Y2K Taskbar")
            s.button?.toolTip = "Switch to Y2K Taskbar"
            s.button?.target = self
            s.button?.action = #selector(back)
            statusItem = s
        }
    }

    @objc func back() { m.toggle() }

    /// Opening the app again also brings the bar back.
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !m.on { m.toggle() }
        return false
    }

    func applicationWillTerminate(_ n: Notification) { m.putBack() }

    func place() {
        let f = screen.frame
        bar.setFrame(NSRect(x: f.minX, y: f.minY, width: f.width, height: barHeight), display: true)
        let top = max(screen.safeAreaInsets.top, f.maxY - screen.visibleFrame.maxY)
        cover.setFrame(NSRect(x: f.minX, y: f.maxY - top, width: f.width, height: top), display: true)
    }

    func showMenu(_ on: Bool) {
        tip(nil, .zero)
        guard on else { menu.orderOut(nil); menu.contentView = nil; return }
        m.moreOpen = false
        m.query = ""
        m.loadApps()
        let f = screen.frame
        menu.takesKeys = true
        menu.hasShadow = true
        menu.contentView = Host(rootView: StartMenu(m: m))
        menu.setFrame(NSRect(x: f.minX, y: f.minY + barHeight, width: 340, height: min(520, f.height - 120)), display: true)
        menu.makeKeyAndOrderFront(nil)
    }

    func showMore(_ on: Bool) {
        tip(nil, .zero)
        guard on else { more.orderOut(nil); more.contentView = nil; return }
        m.menuOpen = false
        let f = screen.frame
        let v = Host(rootView: MoreIcons(m: m, tip: { [weak self] text, r in
            guard let self else { return }
            self.tip(text, r.offsetBy(dx: self.more.frame.minX - f.minX, dy: 0), self.more.frame.height + 4)
        }))
        let s = v.fittingSize
        more.contentView = v
        more.hasShadow = true
        more.setFrame(NSRect(x: min(max(f.minX + 4, f.minX + m.moreX - s.width / 2), f.maxX - s.width - 4), y: f.minY + barHeight + 4,
                             width: s.width, height: s.height), display: true)
        more.orderFrontRegardless()
    }

    func tip(_ text: String?, _ r: CGRect, _ lift: CGFloat = 0) {
        tipWork?.cancel()
        guard let text, !m.menuOpen, !tracking else { tipPanel.orderOut(nil); return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.tracking else { return }
            let v = Host(rootView: Text(text).font(.system(size: 12)).foregroundStyle(.black).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 3).background(color("#ffffe1")).border(.black))
            let s = v.fittingSize, f = self.screen.frame
            self.tipPanel.contentView = v
            self.tipPanel.ignoresMouseEvents = true
            self.tipPanel.hasShadow = true
            self.tipPanel.setFrame(NSRect(x: min(max(f.minX + 2, f.minX + r.midX - s.width / 2), f.maxX - s.width - 2),
                                          y: f.minY + barHeight + 5 + lift, width: s.width, height: s.height), display: true)
            self.tipPanel.orderFrontRegardless()
        }
        tipWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func showColors() {
        if colorsWindow == nil {
            let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.title = "Taskbar Colors"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: ColorsView(m: m))
            w.setContentSize(NSSize(width: 380, height: 600))
            w.center()
            colorsWindow = w
        }
        NSApp.activate()
        colorsWindow?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - start

let args = CommandLine.arguments
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
func picture(_ m: Model, _ size: NSSize, _ back: some View, _ file: String) {
    let v = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) {
        Spacer(minLength: 0)
        StartMenu(m: m).frame(width: 340, height: 420)
        Bar(m: m, tip: { _, _ in }, colors: {})
    }.frame(width: size.width, height: size.height).background { back })
    v.frame = NSRect(origin: .zero, size: size)
    let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
    w.contentView = v
    RunLoop.main.run(until: Date().addingTimeInterval(1))
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: file))
    exit(0)
}
if args.count >= 3, args[1] == "--snapshot" {                                   // your own bar and menu as a PNG, shows nothing
    let m = Model()
    m.loadApps()
    if args.count == 4 { m.query = args[3] }
    RunLoop.main.run(until: Date().addingTimeInterval(m.set.trayIcons == true ? 7 : 1.5))
    picture(m, NSSize(width: 1470, height: 460), color("#7d9cc8"), args[2])
}
if args.count >= 3, args[1] == "--demo" {                                       // the same with made-up content: --demo out.png [preset]
    let m = Model(demo: args.count == 4 ? args[3] : "Default")
    m.menuOpen = true
    picture(m, NSSize(width: 1100, height: 500), LinearGradient(colors: [color("#3f7fc4"), color("#a9d0ee")], startPoint: .top, endPoint: .bottom), args[2])
}
if args.count == 3, args[1] == "--login" {                                      // --login on | off | status
    let m = Model(demo: "")
    if ["on", "off"].contains(args[2]) { m.atLogin = args[2] == "on" }
    print(m.atLogin ? "opens at login" : "does not open at login")
    exit(0)
}
if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 { exit(0) }
let delegate = Delegate()
app.delegate = delegate
app.run()
