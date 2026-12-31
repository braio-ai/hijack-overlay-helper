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

/// Where the pill sits. It is pinned by the edge nearest to the side of the screen it is on,
/// so that edge stays put when the pill opens and closes.
struct OverlayAnchor: Equatable {
    enum Edge: String { case leading, center, trailing }

    /// The pill at its widest: two 48 pt bubbles, the 200 pt capsule and the gaps.
    static let fullSize = CGSize(width: 310, height: 48)
    static let margin: CGFloat = 8

    var edge: Edge
    /// The screen x of the pinned edge (or of the centre), and the screen y of the pill's centre.
    var x: CGFloat
    var y: CGFloat

    init(edge: Edge, x: CGFloat, y: CGFloat) {
        (self.edge, self.x, self.y) = (edge, x, y)
    }

    /// "edge,x,y", as stored in the settings.
    init?(rawValue: String) {
        let parts = rawValue.split(separator: ",")
        guard parts.count == 3, let edge = Edge(rawValue: String(parts[0])),
              let x = Double(parts[1]), let y = Double(parts[2]) else { return nil }
        self.init(edge: edge, x: x, y: y)
    }

    var rawValue: String { "\(edge.rawValue),\(x),\(y)" }

    static func topTrailing(of area: CGRect) -> OverlayAnchor {
        OverlayAnchor(edge: .trailing, x: area.maxX - 16, y: area.maxY - 16 - fullSize.height / 2)
    }

    /// The anchor for a pill dropped at `pill`: pinned by the third of the screen it lies in.
    static func dropped(pill: CGRect, in area: CGRect) -> OverlayAnchor {
        let third = (pill.midX - area.minX) / area.width
        let anchor = if third < 1 / 3 {
            OverlayAnchor(edge: .leading, x: pill.minX, y: pill.midY)
        } else if third > 2 / 3 {
            OverlayAnchor(edge: .trailing, x: pill.maxX, y: pill.midY)
        } else {
            OverlayAnchor(edge: .center, x: pill.midX, y: pill.midY)
        }
        return anchor.clamped(to: area)
    }

    /// Moved so that even the widest pill is inside `area`.
    func clamped(to area: CGRect) -> OverlayAnchor {
        let width = Self.fullSize.width, half = Self.fullSize.height / 2
        let low = area.minX + Self.margin, high = area.maxX - Self.margin
        let range: ClosedRange<CGFloat> = switch edge {
        case .leading: low...max(low, high - width)
        case .center: (low + width / 2)...max(low + width / 2, high - width / 2)
        case .trailing: (low + width)...max(low + width, high)
        }
        let bottom = area.minY + Self.margin + half
        return OverlayAnchor(edge: edge, x: min(max(x, range.lowerBound), range.upperBound),
                             y: min(max(y, bottom), max(bottom, area.maxY - Self.margin - half)))
    }

    /// The origin of a panel of `size` that holds the pill `inset` points from its side edges.
    func panelOrigin(size: CGSize, inset: CGFloat) -> CGPoint {
        let left: CGFloat = switch edge {
        case .leading: x - inset
        case .center: x - size.width / 2
        case .trailing: x - size.width + inset
        }
        return CGPoint(x: left, y: y - size.height / 2)
    }

    /// The inverse of `panelOrigin`: where a pill of `width` is on screen inside a panel at `frame`.
    func pillRect(panel frame: CGRect, width: CGFloat, inset: CGFloat) -> CGRect {
        let left: CGFloat = switch edge {
        case .leading: frame.minX + inset
        case .center: frame.midX - width / 2
        case .trailing: frame.maxX - inset - width
        }
        return CGRect(x: left, y: frame.midY - Self.fullSize.height / 2, width: width, height: Self.fullSize.height)
    }
}

enum OverlayPiece { case mic, capsule, action }

/// The floating pill: its window, what it shows, and what a click or a drag does.
@MainActor @Observable
final class OverlayController {
    static let barCount = 18
    /// Room around the pill inside the clear panel, for the shadow and the spring overshoot.
    static let inset: CGFloat = 40

    private(set) var title = ""
    private(set) var blockName = ""
    private(set) var status = OverlayStatus.stopped
    private(set) var anchor: OverlayAnchor
    /// The pill is on screen.
    private(set) var visible = false
    /// The status changed a moment ago: the pill is open and names the new status.
    private(set) var flashing = false
    private(set) var pressed: OverlayPiece?
    /// The last levels, oldest first. All zero while nothing is measured.
    private(set) var levels = [Float](repeating: 0, count: barCount)
    private(set) var metered = false
    private(set) var elapsed = ""

    /// The person closed the pill to its small form. A status change still opens it for a moment.
    var compact: Bool { didSet { UserDefaults.standard.set(compact, forKey: "overlayCompact") } }
    /// The person wants the overlay on screen.
    var shown: Bool { didSet { UserDefaults.standard.set(shown, forKey: "overlayShown"); present() } }
    var expanded: Bool { !compact || flashing }

    @ObservationIgnored var onToggleMic: () -> Void = {}
    @ObservationIgnored var onToggleSession: () -> Void = {}
    @ObservationIgnored var makeMenu: () -> NSMenu = { NSMenu() }
    /// The frames of the pieces in the panel, top-left origin, as SwiftUI lays them out.
    @ObservationIgnored var frames: [OverlayPiece: CGRect] = [:]

    @ObservationIgnored private let panel = OverlayPanel()
    @ObservationIgnored private let meter = LevelMeter()
    @ObservationIgnored private var meterDevice: String?
    @ObservationIgnored private var device = ""
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var flash: Task<Void, Never>?
    @ObservationIgnored private var session: HijackState.Session?
    @ObservationIgnored private var lastSound = Date.now
    @ObservationIgnored private var started: Date?
    @ObservationIgnored private var dragging = false

    init() {
        let defaults = UserDefaults.standard
        compact = defaults.bool(forKey: "overlayCompact")
        shown = defaults.object(forKey: "overlayShown") as? Bool ?? true
        anchor = defaults.string(forKey: "overlayAnchor").flatMap(OverlayAnchor.init(rawValue:))
            ?? .topTrailing(of: NSScreen.main?.visibleFrame ?? .zero)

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
        present()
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
        title = session?.name ?? "Choose a session"
        if session?.running == true {
            started = started ?? .now
            // A session that starts brings back an overlay that was closed: its state matters now.
            if !wasRunning && !shown { shown = true }
        } else {
            started = nil
            elapsed = ""
        }
        refreshStatus()
        present()
    }

    func resetPosition() {
        anchor = .topTrailing(of: NSScreen.main?.visibleFrame ?? .zero)
        UserDefaults.standard.set(anchor.rawValue, forKey: "overlayAnchor")
        place()
    }

    // MARK: Mouse, from the panel

    func piece(at point: CGPoint) -> OverlayPiece? {
        // A circle's corners are not part of it, but 48 pt targets make that too small to matter.
        frames.first { $0.value.contains(point) }?.key
    }

    func press(_ piece: OverlayPiece?) { pressed = piece }

    func click(_ piece: OverlayPiece?) {
        switch piece {
        case .mic: onToggleMic()
        case .action: onToggleSession()
        case .capsule: withAnimation(Self.spring) { compact.toggle() }
        case nil: break
        }
    }

    func dragStarted() { dragging = true }

    /// The window moved. A drag ends when the button is up: pin the pill where it was dropped.
    private func moved() {
        guard dragging else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            Task { try? await Task.sleep(for: .milliseconds(150)); moved() }
            return
        }
        dragging = false
        let width = expanded ? OverlayAnchor.fullSize.width : 130
        let pill = anchor.pillRect(panel: panel.frame, width: width, inset: Self.inset)
        let area = (NSScreen.screens.first { $0.frame.contains(CGPoint(x: pill.midX, y: pill.midY)) } ?? NSScreen.main)?.visibleFrame ?? .zero
        anchor = .dropped(pill: pill, in: area)
        UserDefaults.standard.set(anchor.rawValue, forKey: "overlayAnchor")
        place()
    }

    /// Puts the panel where the anchor says, moved inside a screen if a display went away.
    /// The stored anchor is not changed: it comes back when the display does.
    private func place() {
        let point = CGPoint(x: anchor.x, y: anchor.y)
        let area = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
        panel.setFrameOrigin(anchor.clamped(to: area).panelOrigin(size: panel.frame.size, inset: Self.inset))
    }

    // MARK: State

    private func present() {
        let running = session?.running == true
        if shown && running {
            if meterDevice != device {
                meter.start(deviceName: device)
                meterDevice = device
            }
        } else if meterDevice != nil {
            meter.stop()
            meterDevice = nil
        }
        if shown, timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
        } else if !shown {
            timer?.invalidate()
            timer = nil
        }
        guard shown != visible else { return }
        if shown {
            panel.orderFrontRegardless()
            withAnimation(Self.spring) { visible = true }
        } else {
            withAnimation(.easeIn(duration: 0.25), completionCriteria: .removed) { visible = false } completion: {
                MainActor.assumeIsolated { if !self.visible { self.panel.orderOut(nil) } }
            }
        }
    }

    private func tick() {
        let level = session?.running == true ? meter.level : nil
        metered = level != nil
        if let level {
            levels.removeFirst()
            levels.append(level)
            if level > 0 { lastSound = .now }
        }
        if let started {
            let seconds = Int(Date.now.timeIntervalSince(started))
            let text = seconds >= 3600
                ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                : String(format: "%02d:%02d", seconds / 60, seconds % 60)
            if text != elapsed { elapsed = text }
        }
        refreshStatus()
    }

    private func refreshStatus() {
        let new = OverlayStatus(session: session, quiet: metered && Date.now.timeIntervalSince(lastSound) >= 5)
        guard new != status else { return }
        withAnimation(Self.spring) {
            status = new
            flashing = true
        }
        flash?.cancel()
        flash = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            withAnimation(Self.spring) { flashing = false }
        }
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
        let size = CGSize(width: OverlayAnchor.fullSize.width + 2 * OverlayController.inset,
                          height: OverlayAnchor.fullSize.height + 2 * OverlayController.inset)
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        // The glass pieces carry their own shadow.
        hasShadow = false
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    override var canBecomeKey: Bool { false }

    /// Clicks, drags and the menu are handled here: SwiftUI buttons and gestures are unreliable in a window
    /// that is never key, and a drag must start on the same bubbles that take clicks.
    override func sendEvent(_ event: NSEvent) {
        guard let overlay else { return super.sendEvent(event) }
        switch event.type {
        case .rightMouseDown:
            showMenu(event)
        case .leftMouseDown:
            if event.modifierFlags.contains(.control) { return showMenu(event) }
            down = event
            overlay.press(overlay.piece(at: flipped(event.locationInWindow)))
        case .leftMouseDragged:
            guard let start = down,
                  hypot(event.locationInWindow.x - start.locationInWindow.x,
                        event.locationInWindow.y - start.locationInWindow.y) > 3 else { return }
            down = nil
            overlay.press(nil)
            overlay.dragStarted()
            performDrag(with: start)
        case .leftMouseUp:
            guard down != nil else { return }
            down = nil
            overlay.press(nil)
            overlay.click(overlay.piece(at: flipped(event.locationInWindow)))
        default:
            super.sendEvent(event)
        }
    }

    private func showMenu(_ event: NSEvent) {
        guard let overlay, let contentView else { return }
        NSMenu.popUpContextMenu(overlay.makeMenu(), with: event, for: contentView)
    }

    /// Window points have the origin at the bottom left, SwiftUI's at the top left.
    private func flipped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: frame.height - point.y)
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
