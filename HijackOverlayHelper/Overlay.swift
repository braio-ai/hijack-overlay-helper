import AppKit
import Observation
import SwiftUI

enum OverlayStatus: Equatable {
    case live, muted, quiet, noBlock, stopped

    /// `quiet`: the microphone is on and no sound has reached the output for a while.
    init(session: HijackState.Session?, quiet: Bool) {
        guard let session, session.running else {
            self = .stopped
            return
        }
        self = switch session.micDisabled {
        case true?: .muted
        case nil: .noBlock
        case false?: quiet ? .quiet : .live
        }
    }

    func label(blockName: String) -> String {
        switch self {
        case .live: "On air"
        case .muted: "Muted"
        case .quiet: "No signal"
        case .noBlock: "No “\(blockName)” block"
        case .stopped: "Stopped"
        }
    }
}

/// One of the six places the pill can sit in.
enum OverlaySlot: String, CaseIterable, Identifiable {
    case topLeft = "Top left", topCenter = "Top center", topRight = "Top right"
    case bottomLeft = "Bottom left", bottomCenter = "Bottom center", bottomRight = "Bottom right"

    static let edge: CGFloat = 16

    var id: String { rawValue }

    /// The centre of a pill of `size` in this slot.
    /// `screen` is the whole display, `visible` is what the menu bar and the Dock leave free.
    /// A Dock on the side shifts the middle of the free area away from the notch: `respectDock` picks
    /// which middle the centre slots use.
    func centre(screen: CGRect, visible: CGRect, size: CGSize, respectDock: Bool) -> CGPoint {
        let x: CGFloat = switch self {
        case .topLeft, .bottomLeft: visible.minX + Self.edge + size.width / 2
        case .topCenter, .bottomCenter: respectDock ? visible.midX : screen.midX
        case .topRight, .bottomRight: visible.maxX - Self.edge - size.width / 2
        }
        let y: CGFloat = switch self {
        case .topLeft, .topCenter, .topRight: visible.maxY - Self.edge - size.height / 2
        case .bottomLeft, .bottomCenter, .bottomRight: visible.minY + Self.edge + size.height / 2
        }
        return CGPoint(x: x, y: y)
    }

    static func nearest(to point: CGPoint, screen: CGRect, visible: CGRect, size: CGSize, respectDock: Bool) -> OverlaySlot {
        allCases.min { a, b in
            let p = a.centre(screen: screen, visible: visible, size: size, respectDock: respectDock)
            let q = b.centre(screen: screen, visible: visible, size: size, respectDock: respectDock)
            return hypot(p.x - point.x, p.y - point.y) < hypot(q.x - point.x, q.y - point.y)
        } ?? .topRight
    }
}

/// The floating pill: its window, what it shows, and what a click or a drag does.
/// It is on screen only while the session runs.
@MainActor @Observable
final class OverlayController {
    static let barCount = 12
    /// The status slot, the wave and the padding.
    static let pillSize = CGSize(width: 116, height: 48)
    /// Room around the pill inside the clear panel, for the shadow and the spring overshoot.
    static let inset: CGFloat = 40

    private(set) var blockName = ""
    private(set) var status = OverlayStatus.stopped
    /// The pill is on screen.
    private(set) var visible = false
    private(set) var pressed = false
    /// The last levels, oldest first. All zero while nothing is measured.
    private(set) var levels = [Float](repeating: 0, count: barCount)
    private(set) var metered = false
    /// How many sessions run. More than one is shown as a number in place of the dot.
    private(set) var count = 0
    /// While the pill is dragged: the slot it would land in. nil: no drag.
    private(set) var dropTarget: OverlaySlot?
    /// While the pill is dragged: the six slots inside the zones panel, top-left origin.
    private(set) var zones: [OverlaySlot: CGPoint] = [:]

    /// The person wants the overlay on screen while a session runs.
    var shown: Bool { didSet { UserDefaults.standard.set(shown, forKey: "overlayShown"); present() } }
    var slot: OverlaySlot { didSet { UserDefaults.standard.set(slot.rawValue, forKey: "overlaySlot"); place(animated: true) } }
    /// Centre between the Dock on the side and the other edge, not under the notch.
    var respectDock: Bool { didSet { UserDefaults.standard.set(respectDock, forKey: "overlayRespectDock"); place(animated: true) } }

    @ObservationIgnored var onToggleMic: () -> Void = {}
    @ObservationIgnored var makeMenu: () -> NSMenu = { NSMenu() }

    @ObservationIgnored private let panel = OverlayPanel()
    @ObservationIgnored private let zonesPanel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                                         backing: .buffered, defer: false)
    @ObservationIgnored private let meter = LevelMeter()
    @ObservationIgnored private var meterDevice: String?
    @ObservationIgnored private var device = ""
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var session: HijackState.Session?
    @ObservationIgnored private var lastSound = Date.now
    @ObservationIgnored private var dragging = false
    /// The display the person dropped the pill on. Unknown or unplugged: the main one.
    @ObservationIgnored private var screenName: String?

    init() {
        let defaults = UserDefaults.standard
        shown = defaults.object(forKey: "overlayShown") as? Bool ?? true
        slot = OverlaySlot(rawValue: defaults.string(forKey: "overlaySlot") ?? "") ?? .topRight
        respectDock = defaults.bool(forKey: "overlayRespectDock")
        screenName = defaults.string(forKey: "overlayScreen")

        let host = NSHostingView(rootView: OverlayView(overlay: self))
        // The panel keeps its size: the pill animates inside it.
        host.sizingOptions = []
        panel.contentView = host
        panel.overlay = self

        let zonesHost = NSHostingView(rootView: DropZonesView(overlay: self))
        zonesHost.sizingOptions = []
        zonesPanel.contentView = zonesHost
        zonesPanel.level = .statusBar
        zonesPanel.isOpaque = false
        zonesPanel.backgroundColor = .clear
        zonesPanel.hasShadow = false
        zonesPanel.ignoresMouseEvents = true
        zonesPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        place(animated: false)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(animated: false) }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }

    func update(session: HijackState.Session?, count: Int, blockName: String, device: String) {
        if count != self.count { withAnimation(Self.spring) { self.count = count } }
        let wasRunning = self.session?.running == true
        if session?.running != self.session?.running || session?.micDisabled != self.session?.micDisabled {
            // A fresh start or an unmute gets the full wait before "No signal".
            lastSound = .now
        }
        self.session = session
        self.blockName = blockName
        self.device = device
        // A session that starts brings back an overlay that was hidden: its state matters now.
        if session?.running == true && !wasRunning && !shown { shown = true }
        refreshStatus()
        present()
    }

    // MARK: Mouse, from the panel

    /// `point` is in the panel, and the pill is in its middle.
    func hits(_ point: CGPoint) -> Bool {
        let size = panel.frame.size
        return CGRect(x: (size.width - Self.pillSize.width) / 2, y: (size.height - Self.pillSize.height) / 2,
                      width: Self.pillSize.width, height: Self.pillSize.height).contains(point)
    }

    func press(_ down: Bool) { pressed = down }
    func click() { onToggleMic() }
    func dragStarted() { dragging = true }

    /// The window moved. While the button is down, show where the pill would land; when it is up, put it there.
    private func moved() {
        guard dragging else { return }
        let point = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? targetScreen
        let target = OverlaySlot.nearest(to: point, screen: screen.frame, visible: screen.visibleFrame,
                                         size: Self.pillSize, respectDock: respectDock)
        guard NSEvent.pressedMouseButtons == 0 else {
            showZones(on: screen, target: target)
            // The last move may come before the button is up, and no event follows a still mouse.
            Task { try? await Task.sleep(for: .milliseconds(150)); moved() }
            return
        }
        dragging = false
        withAnimation(.easeOut(duration: 0.2), completionCriteria: .logicallyComplete) { dropTarget = nil } completion: {
            MainActor.assumeIsolated { if self.dropTarget == nil { self.zonesPanel.orderOut(nil) } }
        }
        screenName = screen.localizedName
        UserDefaults.standard.set(screenName, forKey: "overlayScreen")
        // Setting the slot saves it and moves the panel. The same slot again still needs the move.
        if slot == target { place(animated: true) } else { slot = target }
    }

    private func showZones(on screen: NSScreen, target: OverlaySlot) {
        if zonesPanel.frame != screen.frame || zones.isEmpty {
            zonesPanel.setFrame(screen.frame, display: false)
            zones = Dictionary(uniqueKeysWithValues: OverlaySlot.allCases.map { slot in
                let centre = slot.centre(screen: screen.frame, visible: screen.visibleFrame, size: Self.pillSize, respectDock: respectDock)
                return (slot, CGPoint(x: centre.x - screen.frame.minX, y: screen.frame.maxY - centre.y))
            })
        }
        if dropTarget == nil {
            // Under the pill, so the pill is dragged over the zones.
            zonesPanel.order(.below, relativeTo: panel.windowNumber)
        }
        if dropTarget != target { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { dropTarget = target } }
    }

    private var targetScreen: NSScreen {
        NSScreen.screens.first { $0.localizedName == screenName } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    /// Puts the panel in its slot on its display.
    private func place(animated: Bool) {
        guard !NSScreen.screens.isEmpty, !dragging else { return }
        let screen = targetScreen
        let centre = slot.centre(screen: screen.frame, visible: screen.visibleFrame, size: Self.pillSize, respectDock: respectDock)
        let frame = CGRect(x: centre.x - panel.frame.width / 2, y: centre.y - panel.frame.height / 2,
                           width: panel.frame.width, height: panel.frame.height)
        if animated && visible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.28
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
            }
        } else {
            panel.setFrame(frame, display: true)
        }
    }

    // MARK: State

    private func present() {
        let wanted = shown && session?.running == true
        if wanted {
            if meterDevice != device {
                meter.start(deviceName: device)
                meterDevice = device
            }
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
        } else {
            if meterDevice != nil { meter.stop() }
            meterDevice = nil
            timer?.invalidate()
            timer = nil
        }
        guard wanted != visible else { return }
        if wanted {
            panel.orderFrontRegardless()
            withAnimation(Self.spring) { visible = true }
        } else {
            withAnimation(.easeIn(duration: 0.25), completionCriteria: .removed) { visible = false } completion: {
                MainActor.assumeIsolated { if !self.visible { self.panel.orderOut(nil) } }
            }
        }
    }

    private func tick() {
        let level = meter.level
        metered = level != nil
        if let level {
            levels.removeFirst()
            levels.append(level)
            if level > 0 { lastSound = .now }
        }
        refreshStatus()
    }

    private func refreshStatus() {
        let new = OverlayStatus(session: session, quiet: metered && Date.now.timeIntervalSince(lastSound) >= 5)
        // While the pill leaves the screen it keeps its last look.
        guard new != status, new != .stopped else { return }
        withAnimation(Self.spring) { status = new }
    }

    static let spring = Animation.spring(response: 0.52, dampingFraction: 0.6)
}

/// A clear borderless panel above every window and Space. It never takes the keyboard or activates the app.
/// Fully transparent pixels of such a window let clicks through to the app below, as long as
/// `ignoresMouseEvents` is never assigned: setting it, even to false, turns that off.
final class OverlayPanel: NSPanel {
    weak var overlay: OverlayController?
    private var down: NSEvent?

    init() {
        let size = CGSize(width: OverlayController.pillSize.width + 2 * OverlayController.inset,
                          height: OverlayController.pillSize.height + 2 * OverlayController.inset)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // The pill draws its own shadow.
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { false }

    /// Clicks, drags and the menu are handled here: SwiftUI buttons and gestures are unreliable in a window
    /// that is never key, and a drag must start on the same pill that takes the click.
    override func sendEvent(_ event: NSEvent) {
        guard let overlay else { return super.sendEvent(event) }
        switch event.type {
        case .rightMouseDown:
            showMenu(event)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control) { return showMenu(event) }
            down = event
            overlay.press(overlay.hits(event.locationInWindow))
        case .leftMouseDragged:
            guard let start = down,
                  hypot(event.locationInWindow.x - start.locationInWindow.x,
                        event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
            down = nil
            overlay.press(false)
            overlay.dragStarted()
            performDrag(with: start)
        case .leftMouseUp:
            guard down != nil else { return }
            down = nil
            overlay.press(false)
            if overlay.hits(event.locationInWindow) { overlay.click() }
        default:
            super.sendEvent(event)
        }
    }

    private func showMenu(_ event: NSEvent) {
        guard let overlay, let contentView else { return }
        NSMenu.popUpContextMenu(overlay.makeMenu(), with: event, for: contentView)
    }
}

/// A menu item that runs a closure.
final class ActionItem: NSMenuItem {
    private let run: () -> Void

    init(_ title: String, checked: Bool = false, enabled: Bool = true, run: @escaping () -> Void) {
        self.run = run
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func fire() { run() }
}
