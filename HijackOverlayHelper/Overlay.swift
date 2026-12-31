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

/// The floating pill: its window, what it shows, and what a click or a drag does.
/// It is on screen only while the session runs.
@MainActor @Observable
final class OverlayController {
    static let barCount = 12
    /// The status slot, the wave and the padding.
    static let pillSize = CGSize(width: 116, height: 48)
    /// Room around the pill inside the clear panel, for the shadow and the spring overshoot.
    static let inset: CGFloat = 40
    static let margin: CGFloat = 8

    private(set) var blockName = ""
    private(set) var status = OverlayStatus.stopped
    /// The pill is on screen.
    private(set) var visible = false
    private(set) var pressed = false
    /// The last levels, oldest first. All zero while nothing is measured.
    private(set) var levels = [Float](repeating: 0, count: barCount)
    private(set) var metered = false

    /// The person wants the overlay on screen while a session runs.
    var shown: Bool { didSet { UserDefaults.standard.set(shown, forKey: "overlayShown"); present() } }

    @ObservationIgnored var onToggleMic: () -> Void = {}
    @ObservationIgnored var makeMenu: () -> NSMenu = { NSMenu() }

    @ObservationIgnored private let panel = OverlayPanel()
    @ObservationIgnored private let meter = LevelMeter()
    @ObservationIgnored private var meterDevice: String?
    @ObservationIgnored private var device = ""
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var session: HijackState.Session?
    @ObservationIgnored private var lastSound = Date.now
    @ObservationIgnored private var dragging = false
    /// The screen point of the pill's centre, as the person left it. nil: the top right corner.
    @ObservationIgnored private var centre: CGPoint?

    init() {
        let defaults = UserDefaults.standard
        shown = defaults.object(forKey: "overlayShown") as? Bool ?? true
        let saved = (defaults.string(forKey: "overlayCentre") ?? "").split(separator: ",").compactMap { Double($0) }
        if saved.count == 2 { centre = CGPoint(x: saved[0], y: saved[1]) }

        let host = NSHostingView(rootView: OverlayView(overlay: self))
        // The panel keeps its size: the pill animates inside it.
        host.sizingOptions = []
        panel.contentView = host
        panel.overlay = self
        place()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place() }
        }
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.moved() }
        }
    }

    func update(session: HijackState.Session?, blockName: String, device: String) {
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

    func resetPosition() {
        centre = nil
        UserDefaults.standard.removeObject(forKey: "overlayCentre")
        place()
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

    /// The window moved. A drag ends when the button is up: keep the place, pulled inside the screen.
    private func moved() {
        guard dragging else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            Task { try? await Task.sleep(for: .milliseconds(150)); moved() }
            return
        }
        dragging = false
        let dropped = CGPoint(x: panel.frame.midX, y: panel.frame.midY)
        let kept = Self.clamped(dropped, to: area(around: dropped))
        centre = kept
        UserDefaults.standard.set("\(kept.x),\(kept.y)", forKey: "overlayCentre")
        place()
    }

    private func area(around point: CGPoint) -> CGRect {
        (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
    }

    /// Puts the panel where the person left the pill, moved inside a screen if a display went away.
    /// The stored place is not changed: it comes back when the display does.
    private func place() {
        let main = NSScreen.main?.visibleFrame ?? .zero
        let wanted = centre ?? CGPoint(x: main.maxX, y: main.maxY)
        let point = Self.clamped(wanted, to: centre == nil ? main : area(around: wanted), margin: centre == nil ? 16 : Self.margin)
        panel.setFrameOrigin(CGPoint(x: point.x - panel.frame.width / 2, y: point.y - panel.frame.height / 2))
    }

    /// The nearest centre that keeps the whole pill `margin` points inside `area`.
    static func clamped(_ centre: CGPoint, to area: CGRect, margin: CGFloat = margin) -> CGPoint {
        let half = CGSize(width: pillSize.width / 2 + margin, height: pillSize.height / 2 + margin)
        return CGPoint(x: min(max(centre.x, area.minX + half.width), max(area.minX + half.width, area.maxX - half.width)),
                       y: min(max(centre.y, area.minY + half.height), max(area.minY + half.height, area.maxY - half.height)))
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
