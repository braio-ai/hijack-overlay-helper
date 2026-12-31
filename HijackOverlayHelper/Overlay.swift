import AppKit
import Observation
import SwiftUI

enum OverlayPosition: String, CaseIterable, Identifiable {
    case topLeft = "Top left", topCenter = "Top center", topRight = "Top right"
    case bottomLeft = "Bottom left", bottomCenter = "Bottom center", bottomRight = "Bottom right"

    var id: String { rawValue }

    var alignment: Alignment {
        switch self {
        case .topLeft: .topLeading
        case .topCenter: .top
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomCenter: .bottom
        case .bottomRight: .bottomTrailing
        }
    }

    func origin(for size: CGSize, in area: CGRect) -> CGPoint {
        let x: CGFloat = switch self {
        case .topLeft, .bottomLeft: area.minX
        case .topCenter, .bottomCenter: area.midX - size.width / 2
        case .topRight, .bottomRight: area.maxX - size.width
        }
        let y: CGFloat = switch self {
        case .topLeft, .topCenter, .topRight: area.maxY - size.height
        case .bottomLeft, .bottomCenter, .bottomRight: area.minY
        }
        return CGPoint(x: x, y: y)
    }
}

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

    var icon: String {
        switch self {
        case .live, .quiet, .stopped: "mic.fill"
        case .muted: "mic.slash.fill"
        case .noBlock: "mic.badge.xmark"
        }
    }

    var color: Color? {
        switch self {
        case .live: .green
        case .muted: .red
        case .quiet, .noBlock: .orange
        case .stopped: nil
        }
    }

    func label(blockName: String) -> String {
        switch self {
        case .live: "On air"
        case .muted: "Microphone muted"
        case .quiet: "No signal"
        case .noBlock: "No “\(blockName)” block"
        case .stopped: "Stopped"
        }
    }
}

/// A click-through panel above every window and Space. The pill inside is compact, and opens with its text
/// for a moment whenever the status changes.
@MainActor @Observable
final class OverlayController {
    static let barCount = 12

    private(set) var title = ""
    private(set) var blockName = ""
    private(set) var position = OverlayPosition.topRight
    private(set) var status = OverlayStatus.stopped
    private(set) var visible = false
    private(set) var expanded = false
    /// The last levels, oldest first. All zero while nothing is measured.
    private(set) var levels = [Float](repeating: 0, count: barCount)
    private(set) var metered = false

    @ObservationIgnored private let panel: NSPanel
    @ObservationIgnored private let meter = LevelMeter()
    @ObservationIgnored private var meterDevice: String?
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var collapse: Task<Void, Never>?
    @ObservationIgnored private var session: HijackState.Session?
    @ObservationIgnored private var preview = false
    @ObservationIgnored private var lastSound = Date.now

    private var shown: Bool { session?.running == true || preview }

    init() {
        panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 420, height: 76),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayView(overlay: self))
        // Always on screen: it is clear and takes no clicks, and the pill animates in and out inside it.
        panel.orderFrontRegardless()
    }

    func update(session: HijackState.Session?, blockName: String, position: OverlayPosition, preview: Bool, device: String) {
        if session?.running != self.session?.running || session?.micDisabled != self.session?.micDisabled {
            // A fresh start or an unmute gets the full wait before "No signal".
            lastSound = .now
        }
        self.session = session
        self.preview = preview
        self.blockName = blockName
        self.position = position
        title = session?.name ?? "No session selected"
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(position.origin(for: panel.frame.size, in: area))
        }

        if shown {
            if meterDevice != device {
                meter.start(deviceName: device)
                meterDevice = device
            }
            if timer == nil {
                timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
            if !visible { withAnimation(Self.spring) { visible = true } }
        } else {
            meter.stop()
            meterDevice = nil
            timer?.invalidate()
            timer = nil
        }
        refreshStatus()
        if collapse == nil { settle() }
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
        guard new != status else { return }
        status = new
        withAnimation(Self.spring) { expanded = true }
        collapse?.cancel()
        collapse = Task {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            collapse = nil
            settle()
        }
    }

    /// The resting look: compact while the session runs, hidden when it does not, open while the settings are.
    private func settle() {
        withAnimation(Self.spring) {
            expanded = preview
            visible = shown
        }
    }

    private static let spring = Animation.spring(response: 0.45, dampingFraction: 0.6)
}

struct OverlayView: View {
    var overlay: OverlayController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: overlay.position.alignment) {
            Color.clear
            if overlay.visible {
                pill.transition(reduceMotion ? .opacity : .scale(scale: 0.4).combined(with: .opacity))
            }
        }
        .padding(16)
        // Springs set by the controller become plain fades.
        .transaction { if reduceMotion { $0.animation = .easeInOut(duration: 0.2) } }
    }

    private var pill: some View {
        let status = overlay.status
        return GlassEffectContainer(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: status.icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(status.color ?? .secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 44, height: 44)
                    .glassEffect(.regular.tint(status.color?.opacity(0.28)), in: .circle)
                HStack(spacing: 10) {
                    Waveform(levels: overlay.levels, status: status, metered: overlay.metered)
                    if overlay.expanded {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(overlay.title).font(.system(size: 12.5, weight: .semibold))
                            Text(status.label(blockName: overlay.blockName))
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .frame(maxWidth: 220, alignment: .leading)
                        .fixedSize()
                        .transition(.opacity)
                    }
                }
                .padding(.horizontal, 13)
                .frame(height: 44)
                .glassEffect(.regular, in: .capsule)
            }
        }
    }
}

/// Live: the recent levels as bars. Muted or stopped: dots. No signal, or no level to read: a slow ripple.
struct Waveform: View {
    var levels: [Float]
    var status: OverlayStatus
    var metered: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var ripples: Bool { status == .quiet || (status == .live && !metered) }

    var body: some View {
        TimelineView(.animation(paused: !ripples || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(levels.indices, id: \.self) { index in
                    let wave = ripples ? 0.5 + 0.5 * sin(time * 2.86 - Double(index) * 0.45) : 0
                    Capsule()
                        .frame(width: 3, height: height(index, wave: wave))
                        .opacity(ripples ? 0.3 + 0.45 * wave : status == .live ? 1 : 0.75)
                }
            }
        }
        .frame(height: 24)
        .foregroundStyle(status == .muted ? Color.red : status == .quiet ? .orange : .primary)
        .animation(.linear(duration: 0.06), value: levels)
    }

    private func height(_ index: Int, wave: Double) -> CGFloat {
        if ripples { return 4 + 3.6 * wave }
        guard status == .live else { return 3 }
        return 4 + CGFloat(levels[index]) * (reduceMotion ? 7 : 18)
    }
}
