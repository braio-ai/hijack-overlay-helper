import AppKit
import Observation

/// Settings, the last known state of Audio Hijack, and the two actions.
@MainActor @Observable
final class AppModel {
    static let audioHijackID = "com.rogueamoeba.audiohijack"

    var sessionName: String { didSet { save(sessionName, "sessionName"); refresh() } }
    var blockName: String { didSet { save(blockName, "blockName"); poll() } }
    /// The audio device the overlay reads the sound level from: the one the session plays into.
    var levelDevice: String { didSet { save(levelDevice, "levelDevice"); refresh() } }
    var sessionHotkey: Hotkey? { didSet { save(sessionHotkey?.rawValue, "sessionHotkey"); applyHotkeys() } }
    var micHotkey: Hotkey? { didSet { save(micHotkey?.rawValue, "micHotkey"); applyHotkeys() } }
    var overlayHotkey: Hotkey? { didSet { save(overlayHotkey?.rawValue, "overlayHotkey"); applyHotkeys() } }
    /// Opens the settings window. Set by a view: only SwiftUI can open its own window.
    var openSettings: () -> Void = {}

    /// nil: Audio Hijack is not running, or has not answered yet.
    private(set) var state: HijackState?

    let overlay = OverlayController()
    let updater = Updater()
    let reports = ErrorReports()
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HijackOverlayHelper")
    private var stateFile: URL { folder.appendingPathComponent("state.json") }
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var commandCount = 0
    /// Status commands sent since the last answer of Audio Hijack.
    private var unanswered = 0
    private var pending = PendingCommands()

    init() {
        let defaults = UserDefaults.standard
        sessionName = defaults.string(forKey: "sessionName") ?? ""
        blockName = defaults.string(forKey: "blockName") ?? "Input Mic"
        levelDevice = defaults.string(forKey: "levelDevice") ?? "Hijack Mic"
        // ⌃⌥⌘H, ⌃⌥⌘M and ⌃⌥⌘O until the person records their own.
        let modifiers = NSEvent.ModifierFlags([.control, .option, .command]).carbon
        sessionHotkey = defaults.string(forKey: "sessionHotkey").map(Hotkey.init(rawValue:))
            ?? Hotkey(keyCode: 4, modifiers: modifiers, label: "⌃⌥⌘H")
        micHotkey = defaults.string(forKey: "micHotkey").map(Hotkey.init(rawValue:))
            ?? Hotkey(keyCode: 46, modifiers: modifiers, label: "⌃⌥⌘M")
        overlayHotkey = defaults.string(forKey: "overlayHotkey").map(Hotkey.init(rawValue:))
            ?? Hotkey(keyCode: 31, modifiers: modifiers, label: "⌃⌥⌘O")
        overlay.onToggleMic = { [weak self] in self?.toggleMic() }
        overlay.makeMenu = { [weak self] in self?.overlayMenu() ?? NSMenu() }

        try? FileManager.default.removeItem(at: folder)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        watchFolder()
        applyHotkeys()
        // Audio Hijack sends no events: a change made in its own window is seen by the next poll.
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        poll()
    }

    /// The session picked in the settings: the one "start" starts.
    var selected: HijackState.Session? { state?.sessions.first { $0.name == sessionName } }
    /// What is on air now: see `HijackState.active`.
    var active: HijackState.Session? { state?.active(selected: sessionName) }
    var runningCount: Int { state?.running.count ?? 0 }
    var sessionActionTitle: String {
        runningCount > 1 ? "Stop \(runningCount) Sessions" : runningCount == 1 ? "Stop Session" : "Start Session"
    }

    var menuIcon: String {
        guard let active, active.running else { return "mic" }
        return active.micDisabled == false ? "mic.fill" : "mic.slash.fill"
    }

    func toggleSession() { send(.toggleSession) }
    func toggleMic() { send(.toggleMic) }

    private var hijackRuns: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: Self.audioHijackID).isEmpty
    }

    /// Sends at once when Audio Hijack answers; otherwise launches it and sends after its first answer.
    private func send(_ action: HijackAction) {
        if state != nil, hijackRuns {
            run(action)
        } else {
            pending.add(action)
            poll()
        }
    }

    private func poll() {
        if pending.expire() {
            NSSound.beep()
            reports.report("Audio Hijack did not take a command after launch")
        }
        if !hijackRuns {
            unanswered = 0
            state = nil
            // Any write to the folder makes us read this file: an old one would pass for an answer.
            try? FileManager.default.removeItem(at: stateFile)
            refresh()
            if !pending.isEmpty { run(.status) }
        } else {
            // 3 polls without an answer: external scripts are off in Audio Hijack, or the script broke.
            unanswered += 1
            if unanswered == 4 { reports.report("Audio Hijack does not answer") }
            run(.status)
        }
    }

    /// Hands a script to Audio Hijack. Opening the file also launches Audio Hijack when it is not running.
    private func run(_ action: HijackAction) {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.audioHijackID) else { return }
        // A new file each time: Audio Hijack may read it after the next command is already written.
        commandCount += 1
        let file = folder.appendingPathComponent("command-\(commandCount).ahcommand")
        let source = HijackScript.source(action: action, session: sessionName, block: blockName, stateFile: stateFile.path)
        guard (try? source.write(to: file, atomically: true, encoding: .utf8)) != nil else {
            reports.report("Command file not written")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        NSWorkspace.shared.open([file], withApplicationAt: app, configuration: configuration)
        Task {
            try? await Task.sleep(for: .seconds(10))
            try? FileManager.default.removeItem(at: file)
        }
    }

    private func watchFolder() {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else {
            reports.report("State folder not watched")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readState() }
        }
        source.resume()
        watcher = source
    }

    private func readState() {
        guard let data = try? Data(contentsOf: stateFile),
              let new = try? JSONDecoder().decode(HijackState.self, from: data) else { return }
        unanswered = 0
        pending.take(for: new, selected: sessionName).forEach(run)
        guard new != state else { return }
        state = new
        refresh()
    }

    private func refresh() {
        overlay.update(session: active, count: runningCount, blockName: blockName, device: levelDevice)
    }

    /// The menu of a right click on the overlay.
    private func overlayMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem(active?.micDisabled == true ? "Unmute Microphone" : "Mute Microphone",
                                enabled: active?.micDisabled != nil) { [weak self] in self?.toggleMic() })
        menu.addItem(ActionItem(sessionActionTitle,
                                enabled: !sessionName.isEmpty || runningCount > 0) { [weak self] in self?.toggleSession() })
        menu.addItem(.separator())
        for session in state?.sessions ?? [] {
            menu.addItem(ActionItem(session.name, checked: session.name == sessionName) { [weak self] in
                self?.sessionName = session.name
            })
        }
        menu.addItem(.separator())
        for slot in OverlaySlot.allCases {
            menu.addItem(ActionItem(slot.rawValue, checked: overlay.slot == slot) { [weak self] in self?.overlay.slot = slot })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("Hide Overlay") { [weak self] in self?.overlay.shown = false })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Settings…") { [weak self] in self?.openSettings() })
        return menu
    }

    private func applyHotkeys() {
        HotkeyCenter.shared.set(id: 1, hotkey: sessionHotkey) { [weak self] in self?.toggleSession() }
        HotkeyCenter.shared.set(id: 2, hotkey: micHotkey) { [weak self] in self?.toggleMic() }
        HotkeyCenter.shared.set(id: 3, hotkey: overlayHotkey) { [weak self] in self?.overlay.shown.toggle() }
    }

    private func save(_ value: String?, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
    }
}
