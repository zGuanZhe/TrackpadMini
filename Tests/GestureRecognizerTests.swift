import Foundation

@main
struct GestureRecognizerTestRunner {
    private static var passed = 0
    private static var failed = 0

    static func main() {
        run("3-finger swipes in all 4 directions", testSwipe3Directions)
        run("3-finger slow drift or diagonal does not misfire", testSwipe3RejectsSlowAndDiagonal)
        run("4-finger tap fires once; 4-finger swipe never triggers tap or 3-finger swipe", testTap4And4FingerIsolation)
        run("5-finger pinch out and pinch in", testPinch5OutAndIn)
        run("2-finger vertical opposite pinch (thumb up + index down) triggers Cmd+Q", testPinch2VerticalQuit)
        run("2-finger vertical pinch handles widening before closing", testPinch2WideningThenClosing)
        run("2-finger scrolling up/down never triggers Cmd+Q", testTwoFingerScrollNeverQuits)
        run("2-finger horizontal/diagonal pinch-to-zoom never triggers Cmd+Q", testDiagonalZoomNeverQuits)
        run("2-finger single-anchored finger never triggers Cmd+Q", testSingleFingerAnchorNeverQuits)
        run("Palm contacts are rejected cleanly", testPalmRejection)
        run("Brief missing-frame drop does not split active gesture", testMissingFrameTolerance)
        run("At most one gesture fires per touch session", testSingleFirePerSession)

        print("\nGestureRecognizerTests: \(passed) passed, \(failed) failed")
        if failed > 0 { exit(1) }
    }

    // MARK: - Minimal Harness

    private static func run(_ name: String, _ body: () -> Void) {
        let before = failed
        body()
        if failed == before {
            passed += 1
            print("  ✓ \(name)")
        } else {
            print("  ✗ \(name)")
        }
    }

    private static func expect(_ condition: Bool, _ msg: String, file: String = #file, line: Int = #line) {
        if !condition {
            failed += 1
            print("    FAIL (\(URL(fileURLWithPath: file).lastPathComponent):\(line)): \(msg)")
        }
    }

    private static func feed(_ rec: GestureRecognizer, frames: [TouchFrame]) -> [TrackpadGesture] {
        var results: [TrackpadGesture] = []
        for f in frames {
            if let g = rec.process(f).gesture {
                results.append(g)
            }
        }
        return results
    }

    private static func pt(_ id: Int, _ x: Double, _ y: Double, size: Float = 1.0, state: Int = 4) -> TouchPoint {
        TouchPoint(id: id, x: x, y: y, size: size, state: state)
    }

    private static func liftFrames(startingAt t: Double) -> [TouchFrame] {
        [
            TouchFrame(timestamp: t, touches: []),
            TouchFrame(timestamp: t + 0.06, touches: []),
        ]
    }

    // MARK: - Tests

    private static func testSwipe3Directions() {
        let cases: [(dx: Double, dy: Double, expected: TrackpadGesture)] = [
            (0.16, 0.0, .swipe3Right),
            (-0.16, 0.0, .swipe3Left),
            (0.0, 0.16, .swipe3Up),
            (0.0, -0.16, .swipe3Down),
        ]

        for c in cases {
            let rec = GestureRecognizer()
            var frames: [TouchFrame] = []
            for step in 0...10 {
                let frac = Double(step) / 10.0
                let t = Double(step) * 0.012
                frames.append(TouchFrame(timestamp: t, touches: [
                    pt(1, 0.40 + c.dx * frac, 0.50 + c.dy * frac),
                    pt(2, 0.50 + c.dx * frac, 0.52 + c.dy * frac),
                    pt(3, 0.60 + c.dx * frac, 0.50 + c.dy * frac),
                ]))
            }
            frames.append(contentsOf: liftFrames(startingAt: 0.20))
            let got = feed(rec, frames: frames)
            expect(got == [c.expected], "expected \([c.expected]), got \(got)")
        }
    }

    private static func testSwipe3RejectsSlowAndDiagonal() {
        // Very slow drift over 1.2s
        let slowRec = GestureRecognizer()
        var slowFrames: [TouchFrame] = []
        for step in 0...40 {
            let frac = Double(step) / 40.0
            let t = Double(step) * 0.03
            slowFrames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.40 + 0.09 * frac, 0.50),
                pt(2, 0.50 + 0.09 * frac, 0.50),
                pt(3, 0.60 + 0.09 * frac, 0.50),
            ]))
        }
        expect(feed(slowRec, frames: slowFrames).isEmpty, "slow 3-finger drift should not trigger swipe")

        // 45-degree diagonal move
        let diagRec = GestureRecognizer()
        var diagFrames: [TouchFrame] = []
        for step in 0...10 {
            let frac = Double(step) / 10.0
            let t = Double(step) * 0.012
            diagFrames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.40 + 0.14 * frac, 0.40 + 0.14 * frac),
                pt(2, 0.50 + 0.14 * frac, 0.42 + 0.14 * frac),
                pt(3, 0.60 + 0.14 * frac, 0.40 + 0.14 * frac),
            ]))
        }
        expect(feed(diagRec, frames: diagFrames).isEmpty, "45-degree diagonal move should not trigger swipe")
    }

    private static func testTap4And4FingerIsolation() {
        // Quick clean 4-finger tap
        let tapRec = GestureRecognizer()
        var tapFrames: [TouchFrame] = []
        for step in 0...5 {
            let t = Double(step) * 0.015
            tapFrames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.30, 0.50), pt(2, 0.43, 0.55), pt(3, 0.56, 0.55), pt(4, 0.70, 0.48),
            ]))
        }
        tapFrames.append(contentsOf: liftFrames(startingAt: 0.10))
        expect(feed(tapRec, frames: tapFrames) == [.tap4], "quick 4-finger tap should emit .tap4")

        // 4-finger swipe followed by uneven lift (3 fingers briefly remaining) must trigger NOTHING
        let swipe4Rec = GestureRecognizer()
        var swipe4Frames: [TouchFrame] = []
        for step in 0...8 {
            let frac = Double(step) / 8.0
            let t = Double(step) * 0.015
            swipe4Frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.25 + 0.25 * frac, 0.50),
                pt(2, 0.38 + 0.25 * frac, 0.55),
                pt(3, 0.51 + 0.25 * frac, 0.55),
                pt(4, 0.64 + 0.25 * frac, 0.48),
            ]))
        }
        // 4th finger lifts early while 3 continue moving right
        for step in 9...14 {
            let frac = Double(step) / 14.0
            let t = Double(step) * 0.015
            swipe4Frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.50 + 0.18 * frac, 0.50),
                pt(2, 0.63 + 0.18 * frac, 0.55),
                pt(3, 0.76 + 0.18 * frac, 0.55),
            ]))
        }
        swipe4Frames.append(contentsOf: liftFrames(startingAt: 0.25))
        expect(feed(swipe4Rec, frames: swipe4Frames).isEmpty, "4-finger system swipe must never trigger tap4 or swipe3")
    }

    private static func testPinch5OutAndIn() {
        func makePinch5(startR: Double, endR: Double) -> [TrackpadGesture] {
            let rec = GestureRecognizer()
            var frames: [TouchFrame] = []
            let angles = [0.0, 1.2, 2.4, 3.6, 4.9]
            for step in 0...10 {
                let frac = Double(step) / 10.0
                let r = startR + (endR - startR) * frac
                let t = Double(step) * 0.015
                let touches = angles.enumerated().map { idx, a in
                    pt(idx + 1, 0.5 + cos(a) * r, 0.5 + sin(a) * r)
                }
                frames.append(TouchFrame(timestamp: t, touches: touches))
            }
            frames.append(contentsOf: liftFrames(startingAt: 0.25))
            return feed(rec, frames: frames)
        }

        expect(makePinch5(startR: 0.12, endR: 0.28) == [.pinch5Out], "5-finger spread should emit .pinch5Out")
        expect(makePinch5(startR: 0.28, endR: 0.12) == [.pinch5In], "5-finger close should emit .pinch5In")
    }

    private static func testPinch2VerticalQuit() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        // Realistic right-hand geometry: thumb lower-left moves UP +0.07, index upper-right moves DOWN -0.15
        for step in 0...12 {
            let frac = Double(step) / 12.0
            let t = Double(step) * 0.016
            let thumb = pt(1, 0.44 + 0.015 * frac, 0.28 + 0.075 * frac)
            let index = pt(2, 0.52 - 0.015 * frac, 0.66 - 0.155 * frac)
            frames.append(TouchFrame(timestamp: t, touches: [thumb, index]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.30))
        expect(feed(rec, frames: frames) == [.pinch2VerticalQuit], "thumb up + index down pinch should emit .pinch2VerticalQuit")
    }

    private static func testPinch2WideningThenClosing() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        // First widen slightly over 5 frames, then pinch closed cleanly
        for step in 0...5 {
            let frac = Double(step) / 5.0
            let t = Double(step) * 0.015
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.46, 0.38 - 0.10 * frac),
                pt(2, 0.52, 0.58 + 0.12 * frac),
            ]))
        }
        for step in 1...10 {
            let frac = Double(step) / 10.0
            let t = 0.09 + Double(step) * 0.015
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.46, 0.28 + 0.10 * frac),
                pt(2, 0.52, 0.70 - 0.14 * frac),
            ]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.35))
        expect(feed(rec, frames: frames) == [.pinch2VerticalQuit], "widen-then-pinch should adapt anchor and trigger .pinch2VerticalQuit")
    }

    private static func testTwoFingerScrollNeverQuits() {
        for dir in [-1.0, 1.0] {
            let rec = GestureRecognizer()
            var frames: [TouchFrame] = []
            for step in 0...14 {
                let frac = Double(step) / 14.0
                let t = Double(step) * 0.014
                frames.append(TouchFrame(timestamp: t, touches: [
                    pt(1, 0.45, 0.35 + dir * 0.28 * frac),
                    pt(2, 0.52, 0.62 + dir * 0.26 * frac),
                ]))
            }
            frames.append(contentsOf: liftFrames(startingAt: 0.30))
            expect(feed(rec, frames: frames).isEmpty, "2-finger scroll (dir=\(dir)) must never trigger Cmd+Q")
        }
    }

    private static func testDiagonalZoomNeverQuits() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        // Standard 45-degree diagonal zoom-out pinch
        for step in 0...12 {
            let frac = Double(step) / 12.0
            let t = Double(step) * 0.016
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.30 + 0.14 * frac, 0.32 + 0.12 * frac),
                pt(2, 0.70 - 0.14 * frac, 0.68 - 0.12 * frac),
            ]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.30))
        expect(feed(rec, frames: frames).isEmpty, "diagonal pinch-to-zoom must never trigger Cmd+Q")
    }

    private static func testSingleFingerAnchorNeverQuits() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        // Thumb stationary while only index moves down
        for step in 0...12 {
            let frac = Double(step) / 12.0
            let t = Double(step) * 0.016
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.48, 0.28),
                pt(2, 0.50, 0.68 - 0.26 * frac),
            ]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.30))
        expect(feed(rec, frames: frames).isEmpty, "single-finger anchored pinch must never trigger Cmd+Q")
    }

    private static func testPalmRejection() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        // 3 normal fingers + 1 large resting palm (size = 3.2 > 2.4) should still behave as 3 fingers
        for step in 0...10 {
            let frac = Double(step) / 10.0
            let t = Double(step) * 0.012
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.35 + 0.16 * frac, 0.55),
                pt(2, 0.45 + 0.16 * frac, 0.57),
                pt(3, 0.55 + 0.16 * frac, 0.55),
                pt(9, 0.15, 0.12, size: 3.2),
            ]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.20))
        expect(feed(rec, frames: frames) == [.swipe3Right], "large palm contact should be ignored so 3-finger swipe succeeds")
    }

    private static func testMissingFrameTolerance() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        for step in 0...12 {
            let frac = Double(step) / 12.0
            let t = Double(step) * 0.012
            var touches = [
                pt(1, 0.40 + 0.18 * frac, 0.50),
                pt(2, 0.50 + 0.18 * frac, 0.52),
            ]
            // Drop finger 3 for 1 frame mid-swipe
            if step != 5 {
                touches.append(pt(3, 0.60 + 0.18 * frac, 0.50))
            }
            frames.append(TouchFrame(timestamp: t, touches: touches))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.25))
        expect(feed(rec, frames: frames) == [.swipe3Right], "single missing sensor frame should not break 3-finger swipe")
    }

    private static func testSingleFirePerSession() {
        let rec = GestureRecognizer()
        var frames: [TouchFrame] = []
        for step in 0...25 {
            let frac = Double(step) / 25.0
            let t = Double(step) * 0.012
            frames.append(TouchFrame(timestamp: t, touches: [
                pt(1, 0.20 + 0.45 * frac, 0.50),
                pt(2, 0.30 + 0.45 * frac, 0.52),
                pt(3, 0.40 + 0.45 * frac, 0.50),
            ]))
        }
        frames.append(contentsOf: liftFrames(startingAt: 0.40))
        expect(feed(rec, frames: frames).count == 1, "long swipe without lift must fire exactly once")
    }
}
