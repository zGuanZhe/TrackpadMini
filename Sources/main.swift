import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// MARK: - Private AX API

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

// MARK: - Minimal Logger

final class MiniLog: @unchecked Sendable {
    static let shared = MiniLog()
    private let lock = NSLock()
    private let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/TrackpadMini.log")
    private let df: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = .current
        return f
    }()

    private init() {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? Int, size > 512_000 {
            try? Data().write(to: url)
        }
    }

    func log(_ message: String) {
        let line = "[\(df.string(from: Date()))] \(message)\n"
        lock.withLock {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

// MARK: - Touch Model

struct TouchPoint: Sendable {
    let id: Int
    let x: Double
    let y: Double
    let size: Float
    let state: Int

    /// Active contact on the glass (making or touching).
    var isTouching: Bool { state == 3 || state == 4 }
    /// Hovering/starting or active contact.
    var isNear: Bool { state >= 2 && state <= 4 }
}

struct TouchFrame: Sendable {
    let timestamp: Double
    let touches: [TouchPoint]
}

enum TrackpadGesture: String, Sendable {
    case swipe3Down = "swipe.3.down"
    case swipe3Up = "swipe.3.up"
    case swipe3Left = "swipe.3.left"
    case swipe3Right = "swipe.3.right"
    case pinch5Out = "pinch.5.out"
    case pinch5In = "pinch.5.in"
    case tap4 = "tap.4"
}

// MARK: - Gesture Recognizer

final class GestureRecognizer {
    private struct Vec2 {
        var x: Double
        var y: Double
        static let zero = Vec2(x: 0, y: 0)
        static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x - b.x, y: a.y - b.y) }
        var length: Double { hypot(x, y) }
    }

    // Tuned for crisp 3-finger swipes and thumb+3-finger pinch without misfiring on 4-finger swipes.
    private let palmSize: Float = 2.4
    private let maxMissingFrames = 2
    private let minFramesSeen = 2
    private let liftGrace: Double = 0.045

    private let swipe3Distance: Double = 0.075
    private let swipe3Dominance: Double = 1.45
    private let swipe3MinSpeed: Double = 0.22
    private let speedWindow: Double = 0.12

    private let pinch5LogRatio: Double = log(1.20)
    private let pinch5MinSpread: Double = 0.03
    private let pinch5MinDeltaSpread: Double = 0.025

    private let tap4MinDuration: Double = 0.01
    private let tap4MaxDuration: Double = 0.35
    private let tap4MaxMove: Double = 0.045

    private var seen: [Int: Int] = [:]
    private var palms: Set<Int> = []
    private var positions: [Int: Vec2] = [:]
    private var missing: [Int: Int] = [:]

    private var active = false
    private var fired = false
    private var maxFingers = 0
    private var touchingPeak = 0
    private var sessionStartTime: Double = 0
    private var lastTouchTime: Double = 0
    private var tracks: [Int: (start: Vec2, maxMove: Double)] = [:]

    // 3-finger swipe tracking
    private var swipe3Active = false
    private var swipe3Anchor = Vec2.zero
    private var swipe3History: [(t: Double, c: Vec2)] = []

    // 5-finger pinch tracking
    private var pinch5Active = false
    private var pinch5InitialSpread: Double = 0
    private var pinch5Anchor = Vec2.zero

    func reset() {
        seen = [:]
        palms = []
        positions = [:]
        missing = [:]
        active = false
        fired = false
        maxFingers = 0
        touchingPeak = 0
        sessionStartTime = 0
        lastTouchTime = 0
        tracks = [:]
        swipe3Active = false
        swipe3History = []
        pinch5Active = false
        pinch5InitialSpread = 0
    }

    /// Returns recognized gesture (at most one per touch session) plus finger counts for scroll suppression.
    func process(_ frame: TouchFrame) -> (gesture: TrackpadGesture?, touchingCount: Int, nearCount: Int) {
        let t = frame.timestamp

        // Track how many frames each contact ID has appeared.
        var nextSeen: [Int: Int] = [:]
        for touch in frame.touches {
            nextSeen[touch.id] = max(nextSeen[touch.id] ?? 0, (seen[touch.id] ?? 0) + 1)
        }
        for (id, count) in seen where positions[id] != nil && nextSeen[id] == nil {
            nextSeen[id] = count
        }
        seen = nextSeen

        // Update palm set from all near contacts.
        let nearContacts = frame.touches.filter { $0.isNear }
        let big = Set(nearContacts.filter { $0.size > palmSize }.map(\.id))
        palms = palms.intersection(frame.touches.map(\.id)).union(big)

        let nonPalmNear = nearContacts.filter { !palms.contains($0.id) }
        let nearCount = nonPalmNear.count

        // Confirmed active touches on glass.
        let confirmed = frame.touches.filter { $0.isTouching && !palms.contains($0.id) && (seen[$0.id] ?? 0) >= minFramesSeen }
        var current: [Int: Vec2] = [:]
        for touch in confirmed {
            current[touch.id] = Vec2(x: touch.x, y: touch.y)
        }

        // Brief missing-frame tolerance so a momentary drop doesn't split a gesture.
        if current.isEmpty {
            missing = [:]
        } else {
            let live = current
            missing = missing.filter { live[$0.key] == nil }
            for (id, pos) in positions where live[id] == nil {
                let n = (missing[id] ?? 0) + 1
                if n <= maxMissingFrames {
                    missing[id] = n
                    current[id] = pos
                } else {
                    missing[id] = nil
                }
            }
        }

        positions = current
        let count = current.count

        if count == 0 {
            var tapGesture: TrackpadGesture? = nil
            if active && !fired {
                let duration = lastTouchTime - sessionStartTime
                if touchingPeak == 4,
                   maxFingers == 4,
                   tracks.count >= 4,
                   duration >= tap4MinDuration,
                   duration <= tap4MaxDuration,
                   tracks.values.allSatisfy({ $0.maxMove <= tap4MaxMove }) {
                    fired = true
                    tapGesture = .tap4
                }
            }
            if active && (tapGesture != nil || (t - lastTouchTime) >= liftGrace) {
                active = false
                fired = false
                maxFingers = 0
                touchingPeak = 0
                sessionStartTime = 0
                tracks = [:]
                swipe3Active = false
                swipe3History = []
                pinch5Active = false
                pinch5InitialSpread = 0
            }
            return (tapGesture, 0, nearCount)
        }

        if !active {
            active = true
            fired = false
            maxFingers = count
            touchingPeak = count
            sessionStartTime = t
            tracks = [:]
            swipe3Active = false
            swipe3History = []
            pinch5Active = false
            pinch5InitialSpread = 0
        }

        lastTouchTime = t
        touchingPeak = max(touchingPeak, count)
        maxFingers = max(maxFingers, count, nearCount)

        for (id, pos) in current {
            if var tr = tracks[id] {
                tr.maxMove = max(tr.maxMove, (pos - tr.start).length)
                tracks[id] = tr
            } else {
                tracks[id] = (start: pos, maxMove: 0)
            }
        }

        if fired {
            return (nil, count, nearCount)
        }

        // Compute centroid of current touching fingers.
        let centroid = current.values.reduce(Vec2.zero, +)
        let c = Vec2(x: centroid.x / Double(count), y: centroid.y / Double(count))

        // 1) 5-finger pinch (thumb + 4 fingers open / close)
        if count >= 5 {
            swipe3Active = false
            swipe3History = []

            let spread = current.values.reduce(0.0) { $0 + ($1 - c).length } / Double(count)
            if !pinch5Active {
                if spread >= pinch5MinSpread {
                    pinch5Active = true
                    pinch5InitialSpread = spread
                    pinch5Anchor = c
                }
            } else if spread >= pinch5MinSpread && pinch5InitialSpread >= pinch5MinSpread {
                let logRatio = log(spread / pinch5InitialSpread)
                let deltaSpread = abs(spread - pinch5InitialSpread)
                let centroidMove = (c - pinch5Anchor).length
                if abs(logRatio) >= pinch5LogRatio,
                   deltaSpread >= pinch5MinDeltaSpread,
                   centroidMove < max(0.14, deltaSpread * 3.0) {
                    fired = true
                    return (logRatio > 0 ? .pinch5Out : .pinch5In, count, nearCount)
                }
            }
            return (nil, count, nearCount)
        } else {
            pinch5Active = false
        }

        // 2) 3-finger swipe — ONLY if this touch session never reached 4+ fingers.
        if count == 3 && maxFingers <= 3 {
            if !swipe3Active {
                swipe3Active = true
                swipe3Anchor = c
                swipe3History = [(t, c)]
            } else {
                swipe3History.append((t, c))
                let cutoff = t - speedWindow
                while swipe3History.count > 2, swipe3History[0].t < cutoff {
                    swipe3History.removeFirst()
                }
                let delta = c - swipe3Anchor
                let ax = abs(delta.x)
                let ay = abs(delta.y)
                let major = max(ax, ay)
                let minor = min(ax, ay)

                if major >= swipe3Distance && major >= minor * swipe3Dominance {
                    let ref = swipe3History.first ?? (t, swipe3Anchor)
                    let dt = max(t - ref.t, 0.016)
                    let speed = (c - ref.c).length / dt
                    if speed >= swipe3MinSpeed {
                        fired = true
                        let gesture: TrackpadGesture
                        if ax > ay {
                            gesture = delta.x > 0 ? .swipe3Right : .swipe3Left
                        } else {
                            gesture = delta.y > 0 ? .swipe3Up : .swipe3Down
                        }
                        return (gesture, count, nearCount)
                    }
                }
            }
        } else {
            swipe3Active = false
            swipe3History = []
        }

        return (nil, count, nearCount)
    }
}

// MARK: - Surgical 3-Finger Scroll Suppressor (Zero Impact on 4-Finger System Gestures)

final class ScrollSuppressor: @unchecked Sendable {
    static let ownEventTag: Int64 = 0x544D36 // "TM6"

    private let lock = NSLock()
    private var wantedArmed = false
    private var momentumWindow = false

    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var armed = false
    private var lifted = false
    private var swallowMomentum = false
    private var disarmTimer: CFRunLoopTimer?

    // CGScrollPhase / CGMomentumScrollPhase raw values
    private static let phaseBegan: Int64 = 1
    private static let phaseChanged: Int64 = 2
    private static let phaseEnded: Int64 = 4
    private static let phaseCancelled: Int64 = 8
    private static let phaseMayBegin: Int64 = 128
    private static let momentumEnd: Int64 = 3

    init() {
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread { [weak self] in
            let rl = CFRunLoopGetCurrent()
            self?.runLoop = rl
            ready.signal()
            let keepAlive = CFRunLoopTimerCreateWithHandler(nil, .greatestFiniteMagnitude, 0, 0, 0) { _ in }
            CFRunLoopAddTimer(rl, keepAlive, .commonModes)
            CFRunLoopRun()
        }
        thread.qualityOfService = .userInteractive
        thread.name = "TrackpadMini.scrollSuppressor"
        thread.start()
        ready.wait()
    }

    /// Called on the MultitouchSupport thread every frame.
    /// Arms strictly for 3-finger touches; immediately force-disarms if a 4th finger appears so 4-finger system swipes stay 100% lag-free.
    func update(touchingCount: Int, nearCount: Int) {
        enum Action { case arm, lifted, immediateDisarm }
        let action: Action? = lock.withLock {
            if nearCount >= 4 || touchingCount >= 4 {
                if wantedArmed || momentumWindow {
                    wantedArmed = false
                    momentumWindow = false
                    return .immediateDisarm
                }
                return nil
            }
            let isThreeFinger = (touchingCount == 3) || (nearCount == 3 && touchingCount >= 2)
            if isThreeFinger {
                if !wantedArmed {
                    wantedArmed = true
                    momentumWindow = false
                    return .arm
                }
                return nil
            }
            if wantedArmed && touchingCount == 0 && nearCount == 0 {
                wantedArmed = false
                momentumWindow = true
                return .lifted
            }
            return nil
        }

        guard let action else { return }
        switch action {
        case .arm:
            perform { [self] in arm() }
        case .lifted:
            perform { [self] in onLifted() }
        case .immediateDisarm:
            perform { [self] in disarm() }
        }
    }

    func resetForAccessibility() {
        perform { [self] in
            disarm()
            if let tap { CFMachPortInvalidate(tap) }
            tap = nil
        }
    }

    func forceDisarm() {
        lock.withLock { wantedArmed = false }
        perform { [self] in disarm() }
    }

    private func perform(_ body: @escaping () -> Void) {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, body)
        CFRunLoopWakeUp(runLoop)
    }

    private func installTap() {
        // Intercept ONLY scrollWheel (type 22). Never touches macOS gesture events (29/30/31/32).
        let mask = CGEventMask(1) << CGEventType.scrollWheel.rawValue
        let callback: CGEventTapCallBack = { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            return Unmanaged<ScrollSuppressor>.fromOpaque(info).takeUnretainedValue().handle(type, event)
        }
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            MiniLog.shared.log("scroll suppressor tap unavailable (awaiting Accessibility)")
            return
        }
        CGEvent.tapEnable(tap: port, enable: false)
        CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
        tap = port
    }

    private func arm() {
        cancelDisarmTimer()
        lifted = false
        if armed { return }
        if tap == nil { installTap() }
        guard let tap else { return }
        armed = true
        swallowMomentum = false
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func onLifted() {
        guard armed else { return }
        lifted = true
        cancelDisarmTimer()
        let timer = CFRunLoopTimerCreateWithHandler(nil, CFAbsoluteTimeGetCurrent() + 1.2, 0, 0, 0) { [weak self] _ in
            self?.disarm()
        }
        disarmTimer = timer
        CFRunLoopAddTimer(runLoop, timer, .commonModes)
    }

    private func disarm() {
        cancelDisarmTimer()
        lock.withLock { momentumWindow = false }
        lifted = false
        swallowMomentum = false
        guard armed else { return }
        armed = false
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
    }

    private func cancelDisarmTimer() {
        if let t = disarmTimer {
            CFRunLoopTimerInvalidate(t)
            disarmTimer = nil
        }
    }

    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout {
            disarm()
            return pass
        }
        if type == .tapDisabledByUserInput { return pass }
        guard armed, event.getIntegerValueField(.eventSourceUserData) != Self.ownEventTag else { return pass }
        guard type == .scrollWheel else { return pass }

        let continuous = event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0
        guard continuous else { return pass }

        let phase = event.getIntegerValueField(.scrollWheelEventScrollPhase)
        let momentum = event.getIntegerValueField(.scrollWheelEventMomentumPhase)

        if momentum != 0 {
            if swallowMomentum || lifted {
                if momentum == Self.momentumEnd {
                    swallowMomentum = false
                    disarm()
                }
                return nil
            }
            return pass
        }

        // After fingers lifted, a brand-new 2-finger scroll belongs to the user — disarm immediately.
        if lifted && (phase == Self.phaseBegan || phase == Self.phaseMayBegin) {
            disarm()
            return pass
        }

        switch phase {
        case Self.phaseChanged:
            return nil
        case Self.phaseEnded:
            swallowMomentum = true
            zeroScroll(event)
            return pass
        case Self.phaseCancelled:
            swallowMomentum = false
            zeroScroll(event)
            return pass
        default:
            zeroScroll(event)
            return pass
        }
    }

    private func zeroScroll(_ event: CGEvent) {
        let fields: [CGEventField] = [
            .scrollWheelEventDeltaAxis1, .scrollWheelEventDeltaAxis2,
            .scrollWheelEventFixedPtDeltaAxis1, .scrollWheelEventFixedPtDeltaAxis2,
            .scrollWheelEventPointDeltaAxis1, .scrollWheelEventPointDeltaAxis2,
        ]
        for f in fields { event.setIntegerValueField(f, value: 0) }
    }
}

// MARK: - Actions (Current-Space Switcher, Smart Close/Restore, FullScreen)

@MainActor
final class ActionExecutor {
    private static let selfBundleID = Bundle.main.bundleIdentifier ?? "com.guan.TrackpadMini"
    private static let browserBundleIDs: Set<String> = [
        "com.google.Chrome",
        "com.apple.Safari",
        "company.thebrowser.Browser",
        "com.microsoft.edgemac",
        "com.brave.Browser",
        "org.mozilla.firefox",
        "app.zen-browser.zen",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
    ]
    private static let tabbedBundleIDs: Set<String> = browserBundleIDs.union([
        // Tabbed editors
        "com.microsoft.VSCode",
        "com.google.antigravity",
        "md.obsidian",
        "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf",
        "dev.zed.Zed",
    ])

    private struct WinItem {
        let id: CGWindowID
        let pid: pid_t
        let appName: String
    }

    private struct WalkState {
        var order: [CGWindowID]
        var cursor: Int
        var lastTarget: CGWindowID
    }

    private struct CloseEntry {
        enum Kind { case window, tab }
        let kind: Kind
        let pid: pid_t
        let name: String
        let bundleURL: URL?
        let time: TimeInterval
    }

    private var walkState: WalkState?
    private var closeHistory: [CloseEntry] = []
    private let maxHistory = 30
    private let tabRestoreCrossAppWindow: TimeInterval = 30

    func run(_ gesture: TrackpadGesture) {
        guard AXIsProcessTrusted() else {
            MiniLog.shared.log("gesture \(gesture.rawValue) skipped: Accessibility not granted")
            return
        }
        switch gesture {
        case .swipe3Down:
            smartClose()
        case .swipe3Up:
            smartRestore()
        case .swipe3Right:
            switchSpaceWindow(direction: .prev)
        case .swipe3Left:
            switchSpaceWindow(direction: .next)
        case .pinch5Out:
            setFullScreen(true)
        case .pinch5In:
            setFullScreen(false)
        case .tap4:
            reloadBrowserTab()
        }
    }

    // MARK: AX Helpers

    private func axValue(_ element: AXUIElement, _ attr: String) -> CFTypeRef? {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attr as CFString, &value)
        return err == .success ? value : nil
    }

    private func focusedWindowOfFrontApp() -> (AXUIElement, NSRunningApplication)? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              app.bundleIdentifier != Self.selfBundleID
        else { return nil }
        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if let w = axValue(axApp, kAXFocusedWindowAttribute) {
            return (w as! AXUIElement, app)
        }
        if let w = axValue(axApp, kAXMainWindowAttribute) {
            return (w as! AXUIElement, app)
        }
        return nil
    }

    private func sendKey(_ keyCode: CGKeyCode, flags: CGEventFlags) {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false)
        else { return }
        down.flags = flags
        up.flags = flags
        down.setIntegerValueField(.eventSourceUserData, value: ScrollSuppressor.ownEventTag)
        up.setIntegerValueField(.eventSourceUserData, value: ScrollSuppressor.ownEventTag)
        down.post(tap: .cghidEventTap)
        usleep(15_000)
        up.post(tap: .cghidEventTap)
    }

    // MARK: Smart Close / Restore

    private func isTabbed(_ app: NSRunningApplication) -> Bool {
        guard let bid = app.bundleIdentifier else { return false }
        return Self.tabbedBundleIDs.contains(bid)
    }

    private func smartClose() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Self.selfBundleID
        else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let name = app.localizedName ?? "\(app.processIdentifier)"
        sendKey(13, flags: .maskCommand) // Cmd+W

        let kind: CloseEntry.Kind = isTabbed(app) ? .tab : .window
        closeHistory.append(CloseEntry(
            kind: kind,
            pid: app.processIdentifier,
            name: name,
            bundleURL: app.bundleURL,
            time: now
        ))
        if closeHistory.count > maxHistory { closeHistory.removeFirst() }
        MiniLog.shared.log("swipe.3.down -> Cmd+W (\(name))")
    }

    private func hasVisibleWindow(pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        if let wins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty {
            return true
        }
        return false
    }

    private func smartRestore() {
        let now = ProcessInfo.processInfo.systemUptime
        let front = NSWorkspace.shared.frontmostApplication

        while let entry = closeHistory.popLast() {
            guard let app = NSRunningApplication(processIdentifier: entry.pid), !app.isTerminated else {
                continue
            }
            switch entry.kind {
            case .tab:
                let sameApp = (front?.processIdentifier == entry.pid)
                guard sameApp || (now - entry.time) < tabRestoreCrossAppWindow else {
                    continue
                }
                if !sameApp {
                    app.activate()
                    usleep(60_000)
                }
                sendKey(17, flags: [.maskCommand, .maskShift]) // Cmd+Shift+T
                MiniLog.shared.log("swipe.3.up -> Cmd+Shift+T (\(entry.name), sameApp=\(sameApp))")
                return
            case .window:
                guard (now - entry.time) < tabRestoreCrossAppWindow, !hasVisibleWindow(pid: entry.pid) else {
                    continue
                }
                if let url = entry.bundleURL {
                    let config = NSWorkspace.OpenConfiguration()
                    config.activates = true
                    NSWorkspace.shared.openApplication(at: url, configuration: config)
                    MiniLog.shared.log("swipe.3.up -> reopen app window (\(entry.name))")
                } else {
                    app.activate()
                    MiniLog.shared.log("swipe.3.up -> activate (\(entry.name))")
                }
                return
            }
        }

        sendKey(17, flags: [.maskCommand, .maskShift]) // Cmd+Shift+T
        MiniLog.shared.log("swipe.3.up -> Cmd+Shift+T (\(front?.localizedName ?? ""))")
    }

    // MARK: Current-Space Window Switching (Excludes Full-Screen / Other Spaces / Hidden)

    private enum SwitchDir { case prev, next }

    private func currentSpaceWindows() -> [WinItem] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return []
        }

        var axWindowsByPID: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var appCache: [pid_t: NSRunningApplication] = [:]
        var result: [WinItem] = []

        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let alpha = info[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let idNum = info[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let w = boundsDict["Width"] as? Double,
                  let h = boundsDict["Height"] as? Double,
                  w >= 100, h >= 100
            else { continue }

            let wid = CGWindowID(idNum.uint32Value)
            let pid = pid_t(pidNum.int32Value)

            let app: NSRunningApplication
            if let cached = appCache[pid] {
                app = cached
            } else if let found = NSRunningApplication(processIdentifier: pid) {
                appCache[pid] = found
                app = found
            } else {
                continue
            }

            if app.activationPolicy != .regular || app.isHidden { continue }
            if app.bundleIdentifier == Self.selfBundleID { continue }

            if axWindowsByPID[pid] == nil {
                var map: [CGWindowID: AXUIElement] = [:]
                let axApp = AXUIElementCreateApplication(pid)
                if let wins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                    for win in wins {
                        var winID: CGWindowID = 0
                        if _AXUIElementGetWindow(win, &winID) == .success {
                            map[winID] = win
                        }
                    }
                }
                axWindowsByPID[pid] = map
            }

            if let axWin = axWindowsByPID[pid]?[wid] {
                if let fs = axValue(axWin, "AXFullScreen") as? Bool, fs {
                    continue
                }
                if let subrole = axValue(axWin, kAXSubroleAttribute) as? String,
                   subrole == "AXSystemDialog" || subrole == "AXFloatingWindow" || subrole == "AXUnknown" {
                    continue
                }
            } else if let map = axWindowsByPID[pid], !map.isEmpty {
                // Non-AX helper window (tooltip/overlay/Chromium helper)
                continue
            }

            result.append(WinItem(id: wid, pid: pid, appName: app.localizedName ?? "\(pid)"))
        }

        return result
    }

    private func isBrowser(_ app: NSRunningApplication) -> Bool {
        guard let bid = app.bundleIdentifier else { return false }
        return Self.browserBundleIDs.contains(bid)
    }

    private func isFrontFullScreenBrowser() -> NSRunningApplication? {
        guard let (win, app) = focusedWindowOfFrontApp(), isBrowser(app) else { return nil }
        guard (axValue(win, "AXFullScreen") as? Bool) == true else { return nil }
        return app
    }

    private func switchSpaceWindow(direction: SwitchDir) {
        // In a full-screen browser, repurpose 3-finger horizontal swipe for tab switching.
        if let browser = isFrontFullScreenBrowser() {
            switch direction {
            case .next:
                sendKey(48, flags: .maskControl) // Ctrl+Tab (next tab)
                MiniLog.shared.log("swipe.3.left -> next tab (\(browser.localizedName ?? ""))")
            case .prev:
                sendKey(48, flags: [.maskControl, .maskShift]) // Ctrl+Shift+Tab (prev tab)
                MiniLog.shared.log("swipe.3.right -> prev tab (\(browser.localizedName ?? ""))")
            }
            return
        }

        let wins = currentSpaceWindows()
        guard wins.count > 1 else {
            MiniLog.shared.log("swipe.3.\(direction == .prev ? "right" : "left") -> <2 non-fullscreen windows on current space")
            return
        }

        let byID = Dictionary(uniqueKeysWithValues: wins.map { ($0.id, $0) })
        let aliveSet = Set(wins.map(\.id))
        let frontID = wins[0].id

        var order: [CGWindowID]
        var cursor: Int

        if let saved = walkState,
           saved.lastTarget == frontID,
           saved.order.contains(frontID) {
            let filtered = saved.order.filter { aliveSet.contains($0) }
            if filtered.count > 1, let idx = filtered.firstIndex(of: frontID) {
                order = filtered
                cursor = idx
            } else {
                order = wins.map(\.id)
                cursor = 0
            }
        } else {
            order = wins.map(\.id)
            cursor = 0
        }

        let delta = (direction == .next) ? -1 : 1
        let nextCursor = (cursor + delta + order.count) % order.count
        let targetID = order[nextCursor]

        guard let target = byID[targetID] else { return }

        let axApp = AXUIElementCreateApplication(target.pid)
        if let axWins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement] {
            for win in axWins {
                var winID: CGWindowID = 0
                if _AXUIElementGetWindow(win, &winID) == .success, winID == target.id {
                    AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                    break
                }
            }
        }
        NSRunningApplication(processIdentifier: target.pid)?.activate()
        walkState = WalkState(order: order, cursor: nextCursor, lastTarget: targetID)
        MiniLog.shared.log("swipe.3.\(direction == .prev ? "right" : "left") -> focus \(target.appName) (id=\(target.id))")
    }

    // MARK: Browser Tab Reload (4-Finger Tap / Click)

    private func reloadBrowserTab() {
        guard let app = NSWorkspace.shared.frontmostApplication, isBrowser(app) else {
            MiniLog.shared.log("tap.4 -> ignored (front app is not browser)")
            return
        }
        sendKey(15, flags: .maskCommand) // Cmd+R
        MiniLog.shared.log("tap.4 -> Reload Cmd+R (\(app.localizedName ?? ""))")
    }

    // MARK: Full Screen

    private func setFullScreen(_ enter: Bool) {
        guard let (win, app) = focusedWindowOfFrontApp() else {
            MiniLog.shared.log("pinch.5.\(enter ? "out" : "in") -> no focused window")
            return
        }
        let currentFS = (axValue(win, "AXFullScreen") as? Bool) ?? false
        if currentFS == enter {
            MiniLog.shared.log("pinch.5.\(enter ? "out" : "in") -> already \(enter ? "fullScreen" : "windowed") (\(app.localizedName ?? ""))")
            return
        }
        let err = AXUIElementSetAttributeValue(win, "AXFullScreen" as CFString, enter ? kCFBooleanTrue : kCFBooleanFalse)
        if err == .success {
            MiniLog.shared.log("pinch.5.\(enter ? "out" : "in") -> AXFullScreen=\(enter) (\(app.localizedName ?? ""))")
        } else {
            // Fallback for apps whose AXFullScreen attribute is read-only
            sendKey(3, flags: [.maskControl, .maskCommand]) // Ctrl+Cmd+F
            MiniLog.shared.log("pinch.5.\(enter ? "out" : "in") -> fallback Ctrl+Cmd+F (axErr=\(err.rawValue), \(app.localizedName ?? ""))")
        }
    }
}

// MARK: - Multitouch Bridge

final class MultitouchEngine: @unchecked Sendable {
    static let shared = MultitouchEngine()

    private let lock = NSLock()
    private var devices: [AnyObject] = []
    private var recognizers: [Int: GestureRecognizer] = [:]
    private let suppressor = ScrollSuppressor()
    private var onGesture: (@Sendable (TrackpadGesture) -> Void)?

    private init() {}

    var deviceCount: Int { lock.withLock { devices.count } }

    func start(onGesture: @escaping @Sendable (TrackpadGesture) -> Void) {
        lock.withLock { self.onGesture = onGesture }
        attach()
    }

    func restart() {
        detach()
        suppressor.forceDisarm()
        lock.withLock { recognizers.removeAll() }
        attach()
    }

    func stop() {
        detach()
        suppressor.forceDisarm()
        lock.withLock {
            recognizers.removeAll()
            onGesture = nil
        }
    }

    func accessibilityBecameTrusted() {
        suppressor.resetForAccessibility()
    }

    private func attach() {
        guard let cfList = MTDeviceCreateList()?.takeRetainedValue() else {
            MiniLog.shared.log("MTDeviceCreateList returned nil")
            return
        }
        let list = cfList as [AnyObject]
        for device in list {
            let ref = Unmanaged.passUnretained(device).toOpaque()
            MTRegisterContactFrameCallback(ref, mtCallback)
            MTDeviceStart(ref, 0)
        }
        lock.withLock { devices = list }
        MiniLog.shared.log("attached \(list.count) multitouch device(s)")
    }

    private func detach() {
        let old = lock.withLock { () -> [AnyObject] in
            defer { devices = [] }
            return devices
        }
        for device in old {
            MTDeviceStop(Unmanaged.passUnretained(device).toOpaque())
        }
    }

    fileprivate func handleFrame(deviceKey: Int, touchesPtr: UnsafePointer<MTTouch>?, count: Int32, timestamp: Double) {
        var points: [TouchPoint] = []
        if let touchesPtr, count > 0 {
            let n = min(Int(count), 32)
            points.reserveCapacity(n)
            for i in 0..<n {
                let t = touchesPtr[i]
                let x = Double(t.normalized.position.x)
                let y = Double(t.normalized.position.y)
                guard x.isFinite, y.isFinite, t.size.isFinite else { continue }
                points.append(TouchPoint(
                    id: Int(t.identifier),
                    x: x,
                    y: y,
                    size: t.size,
                    state: Int(t.state)
                ))
            }
        }

        let frame = TouchFrame(timestamp: timestamp, touches: points)
        let result: (gesture: TrackpadGesture?, touchingCount: Int, nearCount: Int, callback: (@Sendable (TrackpadGesture) -> Void)?) = lock.withLock {
            let rec = recognizers[deviceKey] ?? {
                let r = GestureRecognizer()
                recognizers[deviceKey] = r
                return r
            }()
            let out = rec.process(frame)
            return (out.gesture, out.touchingCount, out.nearCount, onGesture)
        }

        suppressor.update(touchingCount: result.touchingCount, nearCount: result.nearCount)
        if let g = result.gesture, let cb = result.callback {
            cb(g)
        }
    }
}

/// Must return 0 on macOS 27 so system gestures are never suppressed.
private let mtCallback: MTContactCallbackFunction = { device, touches, count, timestamp, _ in
    MultitouchEngine.shared.handleFrame(
        deviceKey: Int(bitPattern: device),
        touchesPtr: touches,
        count: count,
        timestamp: timestamp
    )
    return 0
}

// MARK: - App Delegate & Lifecycle

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let executor = ActionExecutor()
    private var axTimer: Timer?
    private var wasTrusted = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        MiniLog.shared.log("TrackpadMini started (pid=\(ProcessInfo.processInfo.processIdentifier))")

        wasTrusted = AXIsProcessTrusted()
        if !wasTrusted {
            MiniLog.shared.log("Accessibility not trusted yet; prompting user")
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        } else {
            MiniLog.shared.log("Accessibility trusted")
        }

        axTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let trusted = AXIsProcessTrusted()
                if trusted && !self.wasTrusted {
                    self.wasTrusted = true
                    MiniLog.shared.log("Accessibility granted; resetting scroll suppressor")
                    MultitouchEngine.shared.accessibilityBecameTrusted()
                } else if !trusted && self.wasTrusted {
                    self.wasTrusted = false
                    MiniLog.shared.log("Accessibility revoked")
                }
            }
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { _ in
            MultitouchEngine.shared.stop()
        }

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let delegate = self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                MainActor.assumeIsolated {
                    MultitouchEngine.shared.start { gesture in
                        Task { @MainActor in delegate.executor.run(gesture) }
                    }
                    if MultitouchEngine.shared.deviceCount == 0 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            MultitouchEngine.shared.restart()
                        }
                    }
                }
            }
        }

        MultitouchEngine.shared.start { [weak self] gesture in
            Task { @MainActor in self?.executor.run(gesture) }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        axTimer?.invalidate()
        MultitouchEngine.shared.stop()
        MiniLog.shared.log("TrackpadMini stopped")
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
