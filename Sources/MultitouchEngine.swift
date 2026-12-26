import Foundation

/// Attaches to all built-in and external Apple multitouch trackpads via `MultitouchSupport.framework`,
/// feeds normalized frames to per-device `GestureRecognizer` instances, and drives `ScrollSuppressor`.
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

/// Must return 0 on macOS 26/27 so native system gestures are never suppressed.
private let mtCallback: MTContactCallbackFunction = { device, touches, count, timestamp, _ in
    MultitouchEngine.shared.handleFrame(
        deviceKey: Int(bitPattern: device),
        touchesPtr: touches,
        count: count,
        timestamp: timestamp
    )
    return 0
}
