import SwiftUI

/// One glass capsule: a status dot and the wave of the sound.
/// Green and moving: the sound goes out. Red: muted. Orange: the microphone is on and nothing arrives.
struct OverlayView: View {
    var overlay: OverlayController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var status: OverlayStatus { overlay.status }

    private var tint: Color {
        switch status {
        case .live, .stopped: scheme == .dark ? Color(red: 0.19, green: 0.82, blue: 0.35) : Color(red: 0.14, green: 0.60, blue: 0.27)
        case .muted: Color(red: 0.898, green: 0.212, blue: 0.173)
        case .quiet, .noBlock: scheme == .dark ? Color(red: 1, green: 0.62, blue: 0.04) : Color(red: 0.79, green: 0.20, blue: 0)
        }
    }

    var body: some View {
        ZStack {
            Color.clear
            if overlay.visible {
                pill.transition(reduceMotion ? .opacity : .scale(scale: 0.35).combined(with: .opacity))
            }
        }
        // Springs set by the controller become plain fades.
        .transaction { if reduceMotion { $0.animation = .easeInOut(duration: 0.2) } }
    }

    private var pill: some View {
        HStack(spacing: 10) {
            slot
            Waveform(levels: overlay.levels, status: status, metered: overlay.metered, tint: tint)
        }
        .frame(width: OverlayController.pillSize.width, height: OverlayController.pillSize.height)
        .background { surface }
        .glassEffect(.regular, in: .capsule)
        .scaleEffect(overlay.pressed ? 0.94 : 1)
        .animation(.easeOut(duration: 0.1), value: overlay.pressed)
        .keyframeAnimator(initialValue: CGSize(width: 1, height: 1), trigger: status == .muted) { view, scale in
            view.scaleEffect(x: scale.width, y: scale.height)
        } keyframes: { _ in
            // The squash from the reference design, played on mute and on unmute.
            KeyframeTrack {
                CubicKeyframe(reduceMotion ? CGSize(width: 1, height: 1) : CGSize(width: 1.05, height: 0.86), duration: 0.22)
                CubicKeyframe(reduceMotion ? CGSize(width: 1, height: 1) : CGSize(width: 0.98, height: 1.07), duration: 0.22)
                CubicKeyframe(CGSize(width: 1, height: 1), duration: 0.3)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Microphone, \(status.label(blockName: overlay.blockName))\(overlay.count > 1 ? ", \(overlay.count) sessions running" : ""). Click to \(status == .muted ? "unmute" : "mute")")
    }

    /// A near-white plate over the glass, so the pill reads the same on any background,
    /// with a wide soft shadow and a tight one that lift it off the screen.
    private var surface: some View {
        Capsule()
            .fill(scheme == .dark ? Color(white: 0.16).opacity(0.86) : Color.white.opacity(0.88))
            .overlay { Capsule().strokeBorder(scheme == .dark ? Color.white.opacity(0.14) : .black.opacity(0.08), lineWidth: 0.5) }
            .shadow(color: .black.opacity(scheme == .dark ? 0.55 : 0.26), radius: 16, y: 10)
            .shadow(color: .black.opacity(0.10), radius: 3, y: 2)
    }

    private var slot: some View {
        ZStack {
            Circle().fill(tint.opacity(scheme == .dark ? 0.24 : 0.16))
            if status == .quiet || status == .noBlock {
                Image(systemName: "exclamationmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(tint)
            } else if overlay.count > 1 {
                Text("\(overlay.count)").font(.system(size: 11.5, weight: .bold)).foregroundStyle(tint)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Circle().fill(tint).frame(width: 8, height: 8)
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

/// Live: the recent levels as bars. Muted: dots. No signal, or no level to read: a slow ripple.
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
                        .opacity(ripples ? 0.22 + 0.33 * wave : status == .live ? 0.35 + 0.65 * Double(levels[index]) : 0.6)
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

/// The six places the pill can be dropped in, shown over the whole display while it is dragged.
struct DropZonesView: View {
    var overlay: OverlayController

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if overlay.dropTarget != nil {
                ForEach(OverlaySlot.allCases) { slot in
                    let target = overlay.dropTarget == slot
                    Capsule()
                        .strokeBorder(.white.opacity(target ? 0.9 : 0.45), style: StrokeStyle(lineWidth: 1.5, dash: target ? [] : [5, 4]))
                        .background(Capsule().fill(.black.opacity(target ? 0.28 : 0.14)))
                        .frame(width: OverlayController.pillSize.width, height: OverlayController.pillSize.height)
                        .glassEffect(target ? .regular.tint(Color.accentColor.opacity(0.45)) : .clear, in: .capsule)
                        .scaleEffect(target ? 1.12 : 1)
                        .position(overlay.zones[slot] ?? .zero)
                        .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
    }
}
