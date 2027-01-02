import Foundation

/// Commands given while Audio Hijack is closed or still starting. They wait for its first answer:
/// a toggle cannot be sent twice to be sure, the second one would undo the first.
struct PendingCommands {
    /// A later start would put the microphone on air when nobody expects it.
    static let timeout: TimeInterval = 30

    private var actions: [HijackAction] = []
    private var deadline = Date.distantPast

    var isEmpty: Bool { actions.isEmpty }

    /// A repeated press while waiting is impatience, not a second toggle.
    mutating func add(_ action: HijackAction, now: Date = .now) {
        guard !actions.contains(action) else { return }
        actions.append(action)
        deadline = now + Self.timeout
    }

    /// The commands to send now that `state` arrived. Audio Hijack can answer before its sessions are loaded:
    /// then they keep waiting.
    mutating func take(for state: HijackState, selected: String, now: Date = .now) -> [HijackAction] {
        guard now < deadline, state.active(selected: selected) != nil else { return [] }
        defer { actions = [] }
        return actions
    }

    /// Drops the commands that waited too long. True when there were any.
    mutating func expire(now: Date = .now) -> Bool {
        guard !actions.isEmpty, now >= deadline else { return false }
        actions = []
        return true
    }
}
