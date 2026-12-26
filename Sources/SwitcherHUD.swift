import AppKit
import Foundation

/// Non-activating, click-through directional switcher HUD matching the macOS 26+ Liquid Glass Dock
/// (`NSGlassEffectView.style = .clear`), with a graceful `NSVisualEffectView` fallback on macOS 14–15.
@MainActor
final class SwitcherHUD {
    struct Slot {
        let icon: NSImage
        let isClosedApp: Bool
        let isSelected: Bool
    }

    enum ArrowDirection { case left, right }

    private final class NonActivatingPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private var panel: NonActivatingPanel?
    private var glassBackdropView: NSView?
    private var contentStack: NSStackView?
    private var dismissTimer: Timer?

    private let maxVisibleSlots = 10
    private let slotSize: CGFloat = 34
    private let iconSize: CGFloat = 24
    private let selectedIconSize: CGFloat = 28
    private let chevronWidth: CGFloat = 12
    private let slotSpacing: CGFloat = 4
    private let horizontalPadding: CGFloat = 7
    private let verticalPadding: CGFloat = 3
    private let cornerRadius: CGFloat = 20
    private let dismissDelay: TimeInterval = 0.50

    func show(slots: [Slot], selectedIndex: Int, direction: ArrowDirection) {
        guard !slots.isEmpty else { return }

        let visibleSlots: [Slot]
        if slots.count <= maxVisibleSlots {
            visibleSlots = slots
        } else {
            let half = maxVisibleSlots / 2
            let start = max(0, min(selectedIndex - half, slots.count - maxVisibleSlots))
            visibleSlots = Array(slots[start..<(start + maxVisibleSlots)])
        }

        let panel = ensurePanel()
        guard let backdrop = glassBackdropView, let stack = contentStack else { return }

        for sub in stack.arrangedSubviews {
            stack.removeArrangedSubview(sub)
            sub.removeFromSuperview()
        }

        stack.addArrangedSubview(makeChevronView("‹", highlighted: direction == .left))
        for slot in visibleSlots {
            stack.addArrangedSubview(makeSlotView(slot))
        }
        stack.addArrangedSubview(makeChevronView("›", highlighted: direction == .right))

        let totalSlotsWidth = CGFloat(visibleSlots.count) * slotSize
        let totalGaps = CGFloat(visibleSlots.count + 1) * slotSpacing
        let width = horizontalPadding * 2 + chevronWidth * 2 + totalSlotsWidth + totalGaps
        let height = verticalPadding * 2 + slotSize

        let screen = targetScreen()
        let vis = screen.visibleFrame
        let x = round(vis.midX - width * 0.5)
        let y = round(max(screen.frame.minY + 14, vis.minY - 6))
        let frame = NSRect(x: x, y: y, width: width, height: height)

        panel.setFrame(frame, display: false)
        backdrop.frame = NSRect(origin: .zero, size: frame.size)
        #if HAS_LIQUID_GLASS
        if #available(macOS 26.0, *), let glass = backdrop as? NSGlassEffectView {
            glass.cornerRadius = height * 0.5
            glass.contentView?.frame = backdrop.bounds
        }
        #endif
        stack.frame = NSRect(
            x: horizontalPadding,
            y: verticalPadding,
            width: width - horizontalPadding * 2,
            height: slotSize
        )
        stack.layoutSubtreeIfNeeded()

        dismissTimer?.invalidate()
        let wasVisible = panel.isVisible && panel.alphaValue > 0.2
        if !wasVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.06
                ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().alphaValue = 1.0
            }
        } else {
            panel.alphaValue = 1.0
            panel.orderFrontRegardless()
        }

        dismissTimer = Timer.scheduledTimer(withTimeInterval: dismissDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fadeOut()
            }
        }
    }

    func hideImmediately() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        panel?.orderOut(nil)
    }

    private func fadeOut() {
        dismissTimer?.invalidate()
        dismissTimer = nil
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.dismissTimer == nil else { return }
                self.panel?.orderOut(nil)
            }
        })
    }

    private func targetScreen() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        if let s = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) {
            return s
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    private func ensurePanel() -> NonActivatingPanel {
        if let panel { return panel }

        let initialRect = NSRect(x: 0, y: 0, width: 160, height: slotSize + verticalPadding * 2)
        let p = NonActivatingPanel(
            contentRect: initialRect,
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        // Match the macOS 26+ Liquid Glass Dock: pure `.clear` glass with nil tintColor,
        // system appearance, and hasShadow = false so native specular edges render cleanly.
        p.hasShadow = false
        p.ignoresMouseEvents = true
        p.level = .statusBar
        p.hidesOnDeactivate = false
        p.animationBehavior = .none
        p.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = slotSpacing
        stack.distribution = .fill

        let backdrop: NSView
        #if HAS_LIQUID_GLASS
        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView(frame: initialRect)
            glass.style = .clear
            glass.cornerRadius = cornerRadius
            glass.tintColor = nil
            glass.wantsLayer = true
            glass.layer?.borderWidth = 0
            glass.layer?.borderColor = nil

            let inner = NSView(frame: initialRect)
            inner.autoresizingMask = [.width, .height]
            inner.wantsLayer = true
            inner.layer?.backgroundColor = NSColor.clear.cgColor
            inner.addSubview(stack)
            glass.contentView = inner
            backdrop = glass
        } else {
            let vev = NSVisualEffectView(frame: initialRect)
            vev.material = .hudWindow
            vev.blendingMode = .behindWindow
            vev.state = .active
            vev.wantsLayer = true
            vev.layer?.cornerRadius = cornerRadius
            vev.layer?.cornerCurve = .continuous
            vev.layer?.masksToBounds = true
            vev.addSubview(stack)
            backdrop = vev
        }
        #else
        let vev = NSVisualEffectView(frame: initialRect)
        vev.material = .hudWindow
        vev.blendingMode = .behindWindow
        vev.state = .active
        vev.wantsLayer = true
        vev.layer?.cornerRadius = cornerRadius
        vev.layer?.cornerCurve = .continuous
        vev.layer?.masksToBounds = true
        vev.addSubview(stack)
        backdrop = vev
        #endif

        p.contentView = backdrop
        self.panel = p
        self.glassBackdropView = backdrop
        self.contentStack = stack
        return p
    }

    private func makeChevronView(_ symbol: String, highlighted: Bool) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: chevronWidth, height: slotSize))
        container.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: chevronWidth),
            container.heightAnchor.constraint(equalToConstant: slotSize),
        ])
        let label = NSTextField(labelWithString: symbol)
        label.font = NSFont.systemFont(ofSize: 13, weight: highlighted ? .semibold : .regular)
        label.textColor = NSColor.white.withAlphaComponent(highlighted ? 0.92 : 0.24)
        label.alignment = .center
        label.frame = NSRect(x: 0, y: (slotSize - 17) * 0.5 + 1, width: chevronWidth, height: 17)
        container.addSubview(label)
        return container
    }

    private func makeSlotView(_ slot: Slot) -> NSView {
        let box = NSView(frame: NSRect(x: 0, y: 0, width: slotSize, height: slotSize))
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: slotSize),
            box.heightAnchor.constraint(equalToConstant: slotSize),
        ])
        box.wantsLayer = true
        box.layer?.cornerRadius = 10
        box.layer?.cornerCurve = .continuous

        if slot.isSelected {
            box.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.16).cgColor
        }

        let sz = slot.isSelected ? selectedIconSize : iconSize
        let iconOrigin = (slotSize - sz) * 0.5
        let iconView = NSImageView(frame: NSRect(
            x: iconOrigin,
            y: slot.isSelected ? iconOrigin + 1.5 : iconOrigin,
            width: sz,
            height: sz
        ))
        iconView.image = slot.icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.alphaValue = slot.isSelected ? (slot.isClosedApp ? 0.90 : 1.0) : (slot.isClosedApp ? 0.38 : 0.85)
        box.addSubview(iconView)

        if slot.isSelected {
            let dot = NSView(frame: NSRect(x: (slotSize - 3) * 0.5, y: 1.2, width: 3, height: 3))
            dot.wantsLayer = true
            dot.layer?.cornerRadius = 1.5
            dot.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.95).cgColor
            box.addSubview(dot)
        }

        return box
    }
}
