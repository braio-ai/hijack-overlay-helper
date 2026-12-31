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
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("HijackOverlayHelper")
    private var stateFile: URL { folder.appendingPathComponent("state.json") }
    private var watcher: DispatchSourceFileSystemObject?
    private var timer: Timer?
    private var commandCount = 0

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
        overlay.onToggleSession = { [weak self] in self?.toggleSession() }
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

    var selected: HijackState.Session? { state?.sessions.first { $0.name == sessionName } }

    var menuIcon: String {
        guard let selected, selected.running else { return "mic" }
        return selected.micDisabled == false ? "mic.fill" : "mic.slash.fill"
    }

    func toggleSession() { run(.toggleSession) }
    func toggleMic() { run(.toggleMic) }

    private func poll() {
        if NSRunningApplication.runningApplications(withBundleIdentifier: Self.audioHijackID).isEmpty {
            state = nil
            refresh()
        } else {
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
        guard (try? source.write(to: file, atomically: true, encoding: .utf8)) != nil else { return }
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
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.readState() }
        }
        source.resume()
        watcher = source
    }

    private func readState() {
        guard let data = try? Data(contentsOf: stateFile),
              let new = try? JSONDecoder().decode(HijackState.self, from: data),
              new != state else { return }
        state = new
        refresh()
    }

    private func refresh() {
        overlay.update(session: selected, blockName: blockName, device: levelDevice)
    }

    /// The menu of a right click on the overlay.
    private func overlayMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(ActionItem(selected?.micDisabled == true ? "Unmute Microphone" : "Mute Microphone",
                                enabled: selected?.micDisabled != nil) { [weak self] in self?.toggleMic() })
        menu.addItem(ActionItem(selected?.running == true ? "Stop Session" : "Start Session",
                                enabled: !sessionName.isEmpty) { [weak self] in self?.toggleSession() })
        menu.addItem(.separator())
        for session in state?.sessions ?? [] {
            menu.addItem(ActionItem(session.name, checked: session.name == sessionName) { [weak self] in
                self?.sessionName = session.name
            })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem(overlay.compact ? "Open Overlay" : "Shrink Overlay") { [weak self] in self?.overlay.click(.capsule) })
        menu.addItem(ActionItem("Reset Position") { [weak self] in self?.overlay.resetPosition() })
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
