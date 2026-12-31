import AppKit
import SwiftUI

enum OverlayPosition: String, CaseIterable, Identifiable {
    case topLeft = "Top left", topCenter = "Top center", topRight = "Top right"
    case bottomLeft = "Bottom left", bottomCenter = "Bottom center", bottomRight = "Bottom right"

    var id: String { rawValue }

    func origin(for size: CGSize, in area: CGRect, margin: CGFloat = 16) -> CGPoint {
        let x: CGFloat = switch self {
        case .topLeft, .bottomLeft: area.minX + margin
        case .topCenter, .bottomCenter: area.midX - size.width / 2
        case .topRight, .bottomRight: area.maxX - size.width - margin
        }
        let y: CGFloat = switch self {
        case .topLeft, .topCenter, .topRight: area.maxY - size.height - margin
        case .bottomLeft, .bottomCenter, .bottomRight: area.minY + margin
        }
        return CGPoint(x: x, y: y)
    }
}

struct OverlayContent: Equatable {
    var title: String
    var subtitle: String
    var icon: String
    var color: Color

    init(session: HijackState.Session?, blockName: String) {
        title = session?.name ?? "No session selected"
        guard let session, session.running else {
            (subtitle, icon, color) = ("Stopped", "mic", .secondary)
            return
        }
        switch session.micDisabled {
        case false?: (subtitle, icon, color) = ("Microphone on", "mic.fill", .green)
        case true?: (subtitle, icon, color) = ("Microphone muted", "mic.slash.fill", .red)
        case nil: (subtitle, icon, color) = ("No “\(blockName)” block", "mic.badge.xmark", .orange)
        }
    }
}

struct OverlayView: View {
    var content: OverlayContent

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: content.icon)
                .font(.title2)
                .foregroundStyle(content.color)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(content.title).font(.headline)
                Text(content.subtitle).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .fixedSize()
    }
}

/// A click-through panel above every window and Space: visible while the session runs, and for a moment after it stops.
@MainActor
final class OverlayController {
    private let panel: NSPanel
    private var wasRunning = false
    private var hideTask: Task<Void, Never>?

    init() {
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
    }

    func update(session: HijackState.Session?, blockName: String, position: OverlayPosition, preview: Bool) {
        let running = session?.running == true
        let justStopped = wasRunning && !running
        wasRunning = running

        let view = NSHostingView(rootView: OverlayView(content: OverlayContent(session: session, blockName: blockName)))
        let size = view.fittingSize
        panel.contentView = view
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrame(CGRect(origin: position.origin(for: size, in: area), size: size), display: true)
        }

        if running || preview {
            hideTask?.cancel()
            hideTask = nil
            panel.orderFrontRegardless()
        } else if justStopped {
            panel.orderFrontRegardless()
            hideTask = Task {
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled { panel.orderOut(nil) }
            }
        } else if hideTask == nil {
            panel.orderOut(nil)
        }
    }
}
