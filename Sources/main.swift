import AppKit
import ApplicationServices
import Foundation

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

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            MainActor.assumeIsolated {
                self?.executor.observeActivatedApp(app)
            }
        }

        MultitouchEngine.shared.start { [weak self] gesture in
            Task { @MainActor in self?.executor.run(gesture) }
        }

        // Cold-boot safety check: if HID multitouch devices weren't ready yet at launchd start, retry once.
        if MultitouchEngine.shared.deviceCount == 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                if MultitouchEngine.shared.deviceCount == 0 {
                    MiniLog.shared.log("no multitouch devices at boot; retrying attach")
                    MultitouchEngine.shared.restart()
                }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        axTimer?.invalidate()
        MultitouchEngine.shared.stop()
        MiniLog.shared.log("TrackpadMini stopped")
    }
}

MainActor.assumeIsolated {
    // Prevent duplicate instances if LaunchAgent and manual launch overlap.
    if let bundleID = Bundle.main.bundleIdentifier {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
        if !others.isEmpty {
            exit(0)
        }
    }

    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
