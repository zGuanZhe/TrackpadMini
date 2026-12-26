import CoreGraphics
import Foundation

/// Surgical 3-finger scroll suppressor using a dedicated high-priority `CGEventTap` on `.scrollWheel`.
/// Arms strictly when 3 fingers touch the trackpad so 3-finger swipes do not scroll underlying pages,
/// and disarms immediately the instant a 4th finger approaches so native macOS 4-finger gestures stay lag-free.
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

        // After fingers lift, a brand-new 2-finger scroll belongs to the user — disarm immediately.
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
