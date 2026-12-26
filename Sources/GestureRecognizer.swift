import Foundation

// MARK: - Touch Model

struct TouchPoint: Sendable {
    let id: Int
    let x: Double
    let y: Double
    let size: Float
    let state: Int

    /// Active contact on the trackpad glass (making or touching).
    var isTouching: Bool { state == 3 || state == 4 }
    /// Hovering, starting, or active contact.
    var isNear: Bool { state >= 2 && state <= 4 }
}

struct TouchFrame: Sendable {
    let timestamp: Double
    let touches: [TouchPoint]
}

enum TrackpadGesture: String, Sendable, Equatable {
    case swipe3Down = "swipe.3.down"
    case swipe3Up = "swipe.3.up"
    case swipe3Left = "swipe.3.left"
    case swipe3Right = "swipe.3.right"
    case pinch5Out = "pinch.5.out"
    case pinch5In = "pinch.5.in"
    case pinch2VerticalQuit = "pinch.2.vertical.quit"
    case tap4 = "tap.4"
}

// MARK: - Pure Gesture Recognizer

/// Pure, UI-independent multitouch state machine recognizing 8 high-frequency gestures
/// with palm rejection, brief missing-frame tolerance, and strict isolation from 2-finger
/// scrolling and 4-finger macOS system gestures.
final class GestureRecognizer {
    private struct Vec2 {
        var x: Double
        var y: Double
        static let zero = Vec2(x: 0, y: 0)
        static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x + b.x, y: a.y + b.y) }
        static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x - b.x, y: a.y - b.y) }
        var length: Double { hypot(x, y) }
    }

    // Core filtering & session parameters
    private let palmSize: Float = 2.4
    private let maxMissingFrames = 2
    private let minFramesSeen = 2
    private let liftGrace: Double = 0.045

    // 3-finger swipe thresholds
    private let swipe3Distance: Double = 0.075
    private let swipe3Dominance: Double = 1.45
    private let swipe3MinSpeed: Double = 0.22
    private let speedWindow: Double = 0.12

    // 5-finger pinch thresholds
    private let pinch5LogRatio: Double = log(1.20)
    private let pinch5MinSpread: Double = 0.03
    private let pinch5MinDeltaSpread: Double = 0.025

    // 2-finger opposite vertical pinch thresholds (thumb sliding up + index sliding down -> Cmd+Q)
    private let pinch2MinInitialDY: Double = 0.12
    private let pinch2MinVerticalRatio: Double = 0.70
    private let pinch2MinFingerMoveY: Double = 0.032
    private let pinch2MinClosingY: Double = 0.13
    private let pinch2MaxRemainingRatio: Double = 0.56
    private let pinch2VerticalDominance: Double = 1.35
    private let pinch2MaxDuration: Double = 0.85

    // 4-finger tap thresholds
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

    // 2-finger opposite vertical pinch tracking
    private var pinch2Active = false
    private var pinch2LowerID: Int = -1
    private var pinch2UpperID: Int = -1
    private var pinch2LowerStart = Vec2.zero
    private var pinch2UpperStart = Vec2.zero
    private var pinch2StartTime: Double = 0
    private var pinch2InitialDY: Double = 0
    private var pinch2InitialDX: Double = 0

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
        resetPinch2()
    }

    private func resetPinch2() {
        pinch2Active = false
        pinch2LowerID = -1
        pinch2UpperID = -1
        pinch2InitialDY = 0
        pinch2InitialDX = 0
        pinch2StartTime = 0
    }

    /// Processes one raw multitouch frame and returns at most one recognized gesture per touch session,
    /// along with filtered touching/near finger counts for surgical 3-finger scroll suppression.
    func process(_ frame: TouchFrame) -> (gesture: TrackpadGesture?, touchingCount: Int, nearCount: Int) {
        let t = frame.timestamp

        // Count consecutive frames each contact ID has appeared to reject single-frame noise.
        var nextSeen: [Int: Int] = [:]
        for touch in frame.touches {
            nextSeen[touch.id] = max(nextSeen[touch.id] ?? 0, (seen[touch.id] ?? 0) + 1)
        }
        for (id, count) in seen where positions[id] != nil && nextSeen[id] == nil {
            nextSeen[id] = count
        }
        seen = nextSeen

        // Update palm contact set from all near contacts.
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

        // Brief missing-frame tolerance prevents momentary sensor dropouts from splitting gestures.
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
                resetPinch2()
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
            resetPinch2()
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

        let centroid = current.values.reduce(Vec2.zero, +)
        let c = Vec2(x: centroid.x / Double(count), y: centroid.y / Double(count))

        // 1) 5-finger pinch (thumb + 4 fingers open / close)
        if count >= 5 {
            swipe3Active = false
            swipe3History = []
            resetPinch2()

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
            resetPinch2()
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

        // 3) 2-finger opposite vertical pinch (thumb sliding up + index sliding down -> Cmd+Q).
        // Opposite-sign vertical motion makes it 100% immune to 2-finger scrolling, while vertical
        // dominance + substantial closure prevent accidental hits during diagonal pinch-to-zoom.
        if count == 2 && maxFingers == 2 {
            let pair = Array(current)
            let a = pair[0]
            let b = pair[1]
            let lower = a.value.y <= b.value.y ? a : b
            let upper = a.value.y <= b.value.y ? b : a

            if !pinch2Active {
                let dy0 = upper.value.y - lower.value.y
                let dx0 = abs(upper.value.x - lower.value.x)
                if dy0 >= pinch2MinInitialDY && dy0 >= dx0 * pinch2MinVerticalRatio {
                    pinch2Active = true
                    pinch2LowerID = lower.key
                    pinch2UpperID = upper.key
                    pinch2LowerStart = lower.value
                    pinch2UpperStart = upper.value
                    pinch2StartTime = t
                    pinch2InitialDY = dy0
                    pinch2InitialDX = dx0
                }
            } else if let pLower = current[pinch2LowerID], let pUpper = current[pinch2UpperID] {
                let dyNow = max(0, pUpper.y - pLower.y)
                let dxNow = abs(pUpper.x - pLower.x)
                if dyNow > pinch2InitialDY && dyNow >= dxNow * pinch2MinVerticalRatio {
                    pinch2LowerStart = pLower
                    pinch2UpperStart = pUpper
                    pinch2InitialDY = dyNow
                    pinch2InitialDX = dxNow
                    pinch2StartTime = t
                } else {
                    let elapsed = t - pinch2StartTime
                    if elapsed > pinch2MaxDuration {
                        resetPinch2()
                    } else {
                        let dLowerY = pLower.y - pinch2LowerStart.y // thumb moving UP (> 0)
                        let dUpperY = pUpper.y - pinch2UpperStart.y // index moving DOWN (< 0)
                        let closingY = dLowerY - dUpperY
                        let closingX = max(0, pinch2InitialDX - dxNow)
                        let lateralLower = abs(pLower.x - pinch2LowerStart.x)
                        let lateralUpper = abs(pUpper.x - pinch2UpperStart.x)

                        if dLowerY >= pinch2MinFingerMoveY,
                           dUpperY <= -pinch2MinFingerMoveY,
                           closingY >= pinch2MinClosingY,
                           dyNow <= pinch2InitialDY * pinch2MaxRemainingRatio,
                           closingY >= closingX * pinch2VerticalDominance,
                           lateralLower <= closingY * 0.85,
                           lateralUpper <= closingY * 0.85 {
                            fired = true
                            resetPinch2()
                            return (.pinch2VerticalQuit, count, nearCount)
                        }
                    }
                }
            } else {
                resetPinch2()
            }
        } else {
            resetPinch2()
        }

        return (nil, count, nearCount)
    }
}
