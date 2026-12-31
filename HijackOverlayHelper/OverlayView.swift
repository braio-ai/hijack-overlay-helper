import SwiftUI

/// The colours of the soft buttons: a tinted fill with a hairline ring, never a solid red or green.
private struct Soft {
    var fill: Color
    var ring: Color
    var ink: Color

    static func red(_ scheme: ColorScheme) -> Soft {
        let red = Color(red: 0.898, green: 0.212, blue: 0.173)
        return scheme == .dark
            ? Soft(fill: red.opacity(0.24), ring: red.opacity(0.45), ink: Color(red: 0.93, green: 0.45, blue: 0.42))
            : Soft(fill: red.opacity(0.14), ring: red.opacity(0.30), ink: red)
    }

    static func green(_ scheme: ColorScheme) -> Soft {
        scheme == .dark
            ? Soft(fill: Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.12),
                   ring: Color(red: 0.19, green: 0.82, blue: 0.35).opacity(0.24),
                   ink: Color(red: 0.53, green: 0.78, blue: 0.60))
            : Soft(fill: Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.16),
                   ring: Color(red: 0.20, green: 0.78, blue: 0.35).opacity(0.35),
                   ink: Color(red: 0.14, green: 0.54, blue: 0.24))
    }

    static func orange(_ scheme: ColorScheme) -> Soft {
        let ink = scheme == .dark ? Color(red: 1, green: 0.62, blue: 0.04) : Color(red: 0.79, green: 0.20, blue: 0)
        return Soft(fill: ink.opacity(0.18), ring: ink.opacity(0.35), ink: ink)
    }

    static func neutral(_ scheme: ColorScheme) -> Soft {
        Soft(fill: (scheme == .dark ? Color.white.opacity(0.09) : .black.opacity(0.055)), ring: .clear, ink: .secondary)
    }
}

struct OverlayView: View {
    var overlay: OverlayController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @Namespace private var glass

    private var status: OverlayStatus { overlay.status }

    private var alignment: Alignment {
        switch overlay.anchor.edge {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }

    private var statusColor: Soft {
        switch status {
        case .live: .green(scheme)
        case .muted: .red(scheme)
        case .quiet, .noBlock: .orange(scheme)
        case .stopped: .neutral(scheme)
        }
    }

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear
            if overlay.visible {
                pill.transition(reduceMotion ? .opacity : .scale(scale: 0.35).combined(with: .opacity))
            }
        }
        .padding(.horizontal, OverlayController.inset)
        // Springs set by the controller become plain fades.
        .transaction { if reduceMotion { $0.animation = .easeInOut(duration: 0.2) } }
    }

    private var pill: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 0) {
                micBubble
                capsule.padding(.leading, 6)
                if overlay.expanded {
                    actionBubble
                        .padding(.leading, 8)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var micBubble: some View {
        let muted = status == .muted
        return ZStack {
            if muted || status == .quiet || status == .noBlock {
                Circle().fill(statusColor.fill).overlay(Circle().strokeBorder(statusColor.ring, lineWidth: 0.5))
                    .frame(width: 34, height: 34)
                    .transition(.scale(scale: 0.5).combined(with: .opacity))
            }
            Image(systemName: muted ? "mic.slash.fill" : "mic.fill")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(status == .stopped ? AnyShapeStyle(.secondary) : status == .live ? AnyShapeStyle(.primary) : AnyShapeStyle(statusColor.ink))
                .contentTransition(.symbolEffect(.replace))
        }
        .modifier(Bubble(piece: .mic, overlay: overlay, glass: glass, jelly: muted, reduceMotion: reduceMotion))
        .accessibilityLabel(muted ? "Microphone, muted. Click to unmute" : "Microphone, on. Click to mute")
    }

    private var actionBubble: some View {
        let running = status != .stopped
        let soft = running ? Soft.red(scheme) : Soft.green(scheme)
        return ZStack {
            Circle().fill(soft.fill).overlay(Circle().strokeBorder(soft.ring, lineWidth: 0.5))
                .frame(width: 34, height: 34)
            Image(systemName: running ? "stop.fill" : "play.fill")
                .font(.system(size: running ? 11 : 13, weight: .semibold))
                .foregroundStyle(soft.ink)
                .contentTransition(.symbolEffect(.replace))
        }
        .modifier(Bubble(piece: .action, overlay: overlay, glass: glass, jelly: running, reduceMotion: reduceMotion))
        .accessibilityLabel(running ? "Stop session" : "Start session")
    }

    /// Names the new status for a moment after a change, and whenever there is no sound to draw.
    private var showsLabel: Bool { overlay.expanded && (overlay.flashing || status != .live) }

    private var capsule: some View {
        HStack(spacing: 10) {
            if overlay.expanded {
                slot.transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            Group {
                if showsLabel {
                    Text(status == .live ? overlay.title : status == .stopped && overlay.title == "Choose a session"
                        ? overlay.title : status.label(blockName: overlay.blockName))
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(status)
                } else {
                    Waveform(levels: overlay.expanded ? overlay.levels : Array(overlay.levels.suffix(10)),
                             status: status, metered: overlay.metered, tint: statusColor.ink)
                        .frame(maxWidth: overlay.expanded ? .infinity : nil)
                }
            }
            .transition(reduceMotion ? AnyTransition.opacity : AnyTransition(.blurReplace))
            if overlay.expanded, !overlay.elapsed.isEmpty {
                Text(overlay.elapsed)
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: overlay.expanded ? 200 : 76, height: 48)
        .clipped()
        .modifier(Bubble(piece: .capsule, overlay: overlay, glass: glass, jelly: false, reduceMotion: reduceMotion, shape: AnyShape(Capsule())))
        .accessibilityLabel("\(overlay.title), \(status.label(blockName: overlay.blockName)). Click to \(overlay.compact ? "open" : "shrink")")
    }

    private var slot: some View {
        ZStack {
            Circle().fill(statusColor.fill)
            if status == .quiet || status == .noBlock {
                Image(systemName: "exclamationmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(statusColor.ink)
            } else {
                Circle().fill(statusColor.ink).frame(width: 8, height: 8)
                    .phaseAnimator([false, true]) { dot, dim in
                        // Only the live dot breathes.
                        dot.opacity(dim && status == .live && !reduceMotion ? 0.45 : 1)
                            .scaleEffect(dim && status == .live && !reduceMotion ? 0.8 : 1)
                    } animation: { _ in .easeInOut(duration: 0.7) }
            }
        }
        .frame(width: 20, height: 20)
    }
}

/// One glass piece of the pill: the surface, the shadow, the press and the squash when its state flips.
private struct Bubble: ViewModifier {
    var piece: OverlayPiece
    var overlay: OverlayController
    var glass: Namespace.ID
    /// The squash plays each time this flips.
    var jelly: Bool
    var reduceMotion: Bool
    var shape = AnyShape(Circle())

    func body(content: Content) -> some View {
        let squash: [CGSize] = reduceMotion ? [] : [CGSize(width: 1.2, height: 0.84), CGSize(width: 0.92, height: 1.1),
                                                   CGSize(width: 1.04, height: 0.97)]
        return content
            .frame(minWidth: 48, minHeight: 48)
            .glassEffect(.regular, in: shape)
            .glassEffectID(piece, in: glass)
            .shadow(color: .black.opacity(0.16), radius: 13, y: 9)
            .shadow(color: .black.opacity(0.06), radius: 3, y: 2)
            .scaleEffect(overlay.pressed == piece ? 0.92 : 1)
            .animation(.easeOut(duration: 0.1), value: overlay.pressed)
            .keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: jelly) { view, scale in
                view.scaleEffect(x: scale.width, y: scale.height)
            } keyframes: { _ in
                KeyframeTrack {
                    for size in squash { CubicKeyframe(size, duration: 0.18) }
                    CubicKeyframe(CGSize(width: 1, height: 1), duration: 0.16)
                }
            }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { overlay.frames[piece] = $0 }
    }
}

/// Live: the recent levels as bars. Muted or stopped: dots. No signal, or no level to read: a slow ripple.
struct Waveform: View {
    var levels: [Float]
    var status: OverlayStatus
    var metered: Bool
    var tint: Color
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
                        .opacity(ripples ? 0.22 + 0.33 * wave : status == .live ? 0.35 + 0.65 * Double(levels[index]) : 0.5)
                }
            }
        }
        .frame(height: 24)
        .foregroundStyle(status == .live ? AnyShapeStyle(.primary) : AnyShapeStyle(tint))
        .animation(.linear(duration: 0.06), value: levels)
    }

    private func height(_ index: Int, wave: Double) -> CGFloat {
        if ripples { return 4 + 3.6 * wave }
        guard status == .live else { return 3 }
        return 5 + CGFloat(levels[index]) * (reduceMotion ? 7 : 19)
    }
}
