import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// MARK: - Private AX & CoreGraphics Space APIs

@_silgen_name("_AXUIElementGetWindow")
func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32

@_silgen_name("CGSGetActiveSpace")
func CGSGetActiveSpace(_ cid: Int32) -> UInt64

@_silgen_name("CGSCopySpacesForWindows")
func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> CFArray

@_silgen_name("CGSSpaceGetType")
func CGSSpaceGetType(_ cid: Int32, _ sid: UInt64) -> Int32

// MARK: - Action Executor

/// Executes native macOS window, tab, fullscreen, and application lifecycle actions
/// in-process via Accessibility and CoreGraphics Space APIs with zero external subprocesses.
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
        "com.microsoft.VSCode",
        "com.google.antigravity",
        "md.obsidian",
        "com.todesktop.230313mzl4w4u92",
        "com.exafunction.windsurf",
        "dev.zed.Zed",
    ])
    private static let quitProtectedBundleIDs: Set<String> = [
        "com.apple.finder",
        "com.apple.dock",
        "com.apple.loginwindow",
        "com.apple.systemuiserver",
    ]

    private enum SwitchKey: Hashable {
        case window(CGWindowID)
        case closedApp(pid_t)
    }

    private struct SwitchItem {
        let key: SwitchKey
        let pid: pid_t
        let appName: String
        let bundleURL: URL?
        let icon: NSImage
    }

    private struct WalkState {
        var spaceID: UInt64
        var order: [SwitchKey]
        var cursor: Int
        var lastTarget: SwitchKey
        var lastTargetPID: pid_t
        var lastSwitchTime: TimeInterval
    }

    private struct CloseEntry {
        enum Kind { case window, tab }
        let kind: Kind
        let pid: pid_t
        let name: String
        let bundleURL: URL?
        let time: TimeInterval
    }

    private let switcherHUD = SwitcherHUD()
    private var walkState: WalkState?
    private var pidByWindowID: [CGWindowID: pid_t] = [:]
    private var closeHistory: [CloseEntry] = []
    private var seenWithWindowPIDs: Set<pid_t> = []
    private var closedWindowOrder: [pid_t] = []
    private var lastQuitTime: TimeInterval = 0
    private let maxHistory = 30
    private let tabRestoreCrossAppWindow: TimeInterval = 30
    private let quitCooldown: TimeInterval = 1.0

    func observeActivatedApp(_ app: NSRunningApplication) {
        guard app.activationPolicy == .regular,
              app.bundleIdentifier != Self.selfBundleID,
              !app.isTerminated else { return }
        if hasAnyStandardAXWindow(pid: app.processIdentifier) {
            seenWithWindowPIDs.insert(app.processIdentifier)
        }
    }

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
        case .pinch2VerticalQuit:
            quitFrontApp()
        case .tap4:
            reloadBrowserTab()
        }
    }

    // MARK: AX & Keyboard Helpers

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

    // MARK: Smart Close / Restore / Quit

    private func isTabbed(_ app: NSRunningApplication) -> Bool {
        guard let bid = app.bundleIdentifier else { return false }
        return Self.tabbedBundleIDs.contains(bid)
    }

    private func smartClose() {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier != Self.selfBundleID
        else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let pid = app.processIdentifier
        let name = app.localizedName ?? "\(pid)"
        sendKey(13, flags: .maskCommand) // Cmd+W

        seenWithWindowPIDs.insert(pid)
        closedWindowOrder.removeAll { $0 == pid }
        closedWindowOrder.insert(pid, at: 0)
        if closedWindowOrder.count > maxHistory { closedWindowOrder.removeLast() }

        let kind: CloseEntry.Kind = isTabbed(app) ? .tab : .window
        closeHistory.append(CloseEntry(
            kind: kind,
            pid: pid,
            name: name,
            bundleURL: app.bundleURL,
            time: now
        ))
        if closeHistory.count > maxHistory { closeHistory.removeFirst() }
        MiniLog.shared.log("swipe.3.down -> Cmd+W (\(name))")
    }

    private func quitFrontApp() {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastQuitTime >= quitCooldown else {
            MiniLog.shared.log("pinch.2.vertical.quit -> ignored (cooldown)")
            return
        }
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.activationPolicy == .regular,
              app.bundleIdentifier != Self.selfBundleID else {
            MiniLog.shared.log("pinch.2.vertical.quit -> ignored (no regular front app)")
            return
        }
        let bid = app.bundleIdentifier ?? ""
        if Self.quitProtectedBundleIDs.contains(bid) {
            MiniLog.shared.log("pinch.2.vertical.quit -> ignored (protected \(app.localizedName ?? bid))")
            return
        }
        lastQuitTime = now
        sendKey(12, flags: .maskCommand) // Cmd+Q
        MiniLog.shared.log("pinch.2.vertical.quit -> Cmd+Q (\(app.localizedName ?? bid))")
    }

    private func hasAnyStandardAXWindow(pid: pid_t) -> Bool {
        let axApp = AXUIElementCreateApplication(pid)
        guard let wins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement], !wins.isEmpty else {
            return false
        }
        for win in wins {
            if let subrole = axValue(win, kAXSubroleAttribute) as? String,
               subrole == "AXSystemDialog" || subrole == "AXFloatingWindow" || subrole == "AXUnknown" {
                continue
            }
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
                guard (now - entry.time) < tabRestoreCrossAppWindow, !hasAnyStandardAXWindow(pid: entry.pid) else {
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

    // MARK: Current-Space Window Switching (Space-Isolated + Cmd+W Reopen + Directional HUD)

    private enum SwitchDir { case prev, next }

    private func appIcon(for app: NSRunningApplication) -> NSImage {
        if let icon = app.icon { return icon }
        if let url = app.bundleURL {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }

    /// Collects PIDs that own at least one real window on a Fullscreen Space (`type == 4`)
    /// or another Desktop Space (`spaceID != activeSpace`). Hidden Electron/Qt stubs report empty space arrays.
    private func pidsWithWindowOnOtherOrFullscreenSpace(cid: Int32, activeSpace: UInt64) -> Set<pid_t> {
        let allList = (CGWindowListCopyWindowInfo([.excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        var offSpacePIDs: Set<pid_t> = []
        var spaceTypeCache: [UInt64: Int32] = [:]

        for info in allList {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let idNum = info[kCGWindowNumber as String] as? NSNumber,
                  let pidNum = info[kCGWindowOwnerPID as String] as? NSNumber,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let w = boundsDict["Width"] as? Double,
                  let h = boundsDict["Height"] as? Double,
                  w >= 100, h >= 100
            else { continue }

            let pid = pid_t(pidNum.int32Value)
            if offSpacePIDs.contains(pid) { continue }

            let wid = idNum.uint32Value
            guard let spaceNums = CGSCopySpacesForWindows(cid, 0x7, [NSNumber(value: wid)] as CFArray) as? [NSNumber],
                  !spaceNums.isEmpty else {
                continue
            }

            for num in spaceNums {
                let sid = num.uint64Value
                let sType: Int32
                if let cached = spaceTypeCache[sid] {
                    sType = cached
                } else {
                    let t = CGSSpaceGetType(cid, sid)
                    spaceTypeCache[sid] = t
                    sType = t
                }
                if sType == 4 || sid != activeSpace {
                    offSpacePIDs.insert(pid)
                    break
                }
            }
        }
        return offSpacePIDs
    }

    private func currentSpaceSwitchItems(cid: Int32, activeSpace: UInt64) -> (items: [SwitchItem], visibleCount: Int) {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []

        var axWindowsByPID: [pid_t: [CGWindowID: AXUIElement]] = [:]
        var appCache: [pid_t: NSRunningApplication] = [:]
        var visiblePIDs: Set<pid_t> = []
        var result: [SwitchItem] = []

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
                continue
            }

            visiblePIDs.insert(pid)
            seenWithWindowPIDs.insert(pid)
            pidByWindowID[wid] = pid
            result.append(SwitchItem(
                key: .window(wid),
                pid: pid,
                appName: app.localizedName ?? "\(pid)",
                bundleURL: app.bundleURL,
                icon: appIcon(for: app)
            ))
        }

        let visibleCount = result.count

        let runningRegular = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && !$0.isTerminated && !$0.isHidden && $0.bundleIdentifier != Self.selfBundleID
        }
        let runningPIDSet = Set(runningRegular.map(\.processIdentifier))
        seenWithWindowPIDs.formIntersection(runningPIDSet)
        closedWindowOrder.removeAll { !runningPIDSet.contains($0) }

        let offSpacePIDs = pidsWithWindowOnOtherOrFullscreenSpace(cid: cid, activeSpace: activeSpace)

        var closedCandidates: [(orderIdx: Int, item: SwitchItem)] = []
        for app in runningRegular {
            let pid = app.processIdentifier
            if visiblePIDs.contains(pid) { continue }
            if offSpacePIDs.contains(pid) { continue }
            if hasAnyStandardAXWindow(pid: pid) { continue }

            let bid = app.bundleIdentifier ?? ""
            if bid == "com.apple.finder" && !seenWithWindowPIDs.contains(pid) && !closedWindowOrder.contains(pid) {
                continue
            }

            let rank = closedWindowOrder.firstIndex(of: pid) ?? Int.max
            closedCandidates.append((
                orderIdx: rank,
                item: SwitchItem(
                    key: .closedApp(pid),
                    pid: pid,
                    appName: app.localizedName ?? "\(pid)",
                    bundleURL: app.bundleURL,
                    icon: appIcon(for: app)
                )
            ))
        }

        closedCandidates.sort { a, b in
            if a.orderIdx != b.orderIdx { return a.orderIdx < b.orderIdx }
            return a.item.appName < b.item.appName
        }
        result.append(contentsOf: closedCandidates.map(\.item))

        return (result, visibleCount)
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
        if let browser = isFrontFullScreenBrowser() {
            switch direction {
            case .next:
                sendKey(48, flags: .maskControl) // Ctrl+Tab
                MiniLog.shared.log("swipe.3.left -> next tab (\(browser.localizedName ?? ""))")
            case .prev:
                sendKey(48, flags: [.maskControl, .maskShift]) // Ctrl+Shift+Tab
                MiniLog.shared.log("swipe.3.right -> prev tab (\(browser.localizedName ?? ""))")
            }
            return
        }

        let cid = CGSMainConnectionID()
        let activeSpace = CGSGetActiveSpace(cid)
        let activeSpaceType = CGSSpaceGetType(cid, activeSpace)
        let dirLabel = (direction == .prev ? "right" : "left")

        if activeSpaceType == 4 {
            MiniLog.shared.log("swipe.3.\(dirLabel) -> ignored on non-browser fullscreen space (\(activeSpace))")
            return
        }

        let (items, visibleCount) = currentSpaceSwitchItems(cid: cid, activeSpace: activeSpace)
        guard !items.isEmpty else {
            MiniLog.shared.log("swipe.3.\(dirLabel) -> no windows or Cmd+W-closed apps on current space")
            return
        }

        let byKey = Dictionary(uniqueKeysWithValues: items.map { ($0.key, $0) })
        let aliveSet = Set(items.map(\.key))
        let hudDir: SwitcherHUD.ArrowDirection = (direction == .prev) ? .right : .left

        if visibleCount == 0 {
            let order = items.map(\.key)
            let idx = (direction == .prev) ? 0 : (order.count - 1)
            if let target = byKey[order[idx]] {
                activateSwitchItem(
                    target,
                    dirLabel: dirLabel,
                    hudDir: hudDir,
                    spaceID: activeSpace,
                    order: order,
                    byKey: byKey,
                    cursor: idx
                )
            }
            return
        }

        guard items.count > 1 else {
            MiniLog.shared.log("swipe.3.\(dirLabel) -> <2 switchable windows/apps on current space")
            return
        }

        let frontItem = items[0]
        let frontKey = frontItem.key

        var order: [SwitchKey]
        var cursor: Int

        if let saved = walkState, saved.spaceID == activeSpace {
            var updatedOrder: [SwitchKey] = []
            for key in saved.order {
                if aliveSet.contains(key) {
                    if !updatedOrder.contains(key) { updatedOrder.append(key) }
                } else {
                    let pidToMatch: pid_t
                    switch key {
                    case .closedApp(let pid): pidToMatch = pid
                    case .window(let wid): pidToMatch = pidByWindowID[wid] ?? -1
                    }
                    if pidToMatch > 0, let replacement = items.first(where: { $0.pid == pidToMatch }) {
                        if !updatedOrder.contains(replacement.key) {
                            updatedOrder.append(replacement.key)
                        }
                    }
                }
            }
            for item in items where !updatedOrder.contains(item.key) {
                updatedOrder.append(item.key)
            }

            let now = ProcessInfo.processInfo.systemUptime
            if updatedOrder.count > 1 {
                if (now - saved.lastSwitchTime) < 0.45,
                   case .closedApp = saved.lastTarget,
                   let pendingIdx = updatedOrder.firstIndex(of: saved.lastTarget) {
                    order = updatedOrder
                    cursor = pendingIdx
                } else if let idx = updatedOrder.firstIndex(of: frontKey) {
                    order = updatedOrder
                    cursor = idx
                } else {
                    order = items.map(\.key)
                    cursor = 0
                }
            } else {
                order = items.map(\.key)
                cursor = 0
            }
        } else {
            order = items.map(\.key)
            cursor = 0
        }

        let delta = (direction == .prev) ? 1 : -1
        let nextCursor = (cursor + delta + order.count) % order.count
        let targetKey = order[nextCursor]

        guard let target = byKey[targetKey] else { return }
        activateSwitchItem(
            target,
            dirLabel: dirLabel,
            hudDir: hudDir,
            spaceID: activeSpace,
            order: order,
            byKey: byKey,
            cursor: nextCursor
        )
    }

    private func activateSwitchItem(
        _ target: SwitchItem,
        dirLabel: String,
        hudDir: SwitcherHUD.ArrowDirection,
        spaceID: UInt64,
        order: [SwitchKey],
        byKey: [SwitchKey: SwitchItem],
        cursor: Int
    ) {
        let now = ProcessInfo.processInfo.systemUptime

        let slots: [SwitcherHUD.Slot] = order.enumerated().compactMap { idx, key in
            guard let item = byKey[key] else { return nil }
            let isClosed: Bool
            if case .closedApp = key { isClosed = true } else { isClosed = false }
            return SwitcherHUD.Slot(
                icon: item.icon,
                isClosedApp: isClosed,
                isSelected: idx == cursor
            )
        }
        switcherHUD.show(slots: slots, selectedIndex: cursor, direction: hudDir)

        switch target.key {
        case .window(let wid):
            let axApp = AXUIElementCreateApplication(target.pid)
            if let axWins = axValue(axApp, kAXWindowsAttribute) as? [AXUIElement] {
                for win in axWins {
                    var winID: CGWindowID = 0
                    if _AXUIElementGetWindow(win, &winID) == .success, winID == wid {
                        AXUIElementPerformAction(win, kAXRaiseAction as CFString)
                        AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue)
                        break
                    }
                }
            }
            NSRunningApplication(processIdentifier: target.pid)?.activate()
            walkState = WalkState(spaceID: spaceID, order: order, cursor: cursor, lastTarget: target.key, lastTargetPID: target.pid, lastSwitchTime: now)
            MiniLog.shared.log("swipe.3.\(dirLabel) -> focus \(target.appName) (id=\(wid))")

        case .closedApp(let pid):
            if let url = target.bundleURL {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: url, configuration: config)
            } else {
                NSRunningApplication(processIdentifier: pid)?.activate()
            }
            walkState = WalkState(spaceID: spaceID, order: order, cursor: cursor, lastTarget: target.key, lastTargetPID: pid, lastSwitchTime: now)
            MiniLog.shared.log("swipe.3.\(dirLabel) -> reopen Cmd+W app \(target.appName) (pid=\(pid))")
        }
    }

    // MARK: Browser Tab Reload & Full Screen

    private func reloadBrowserTab() {
        guard let app = NSWorkspace.shared.frontmostApplication, isBrowser(app) else {
            MiniLog.shared.log("tap.4 -> ignored (front app is not browser)")
            return
        }
        sendKey(15, flags: .maskCommand) // Cmd+R
        MiniLog.shared.log("tap.4 -> Reload Cmd+R (\(app.localizedName ?? ""))")
    }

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
            sendKey(3, flags: [.maskControl, .maskCommand]) // Ctrl+Cmd+F
            MiniLog.shared.log("pinch.5.\(enter ? "out" : "in") -> fallback Ctrl+Cmd+F (axErr=\(err.rawValue), \(app.localizedName ?? ""))")
        }
    }
}
