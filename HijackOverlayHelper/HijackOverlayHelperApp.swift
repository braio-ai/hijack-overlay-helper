import ServiceManagement
import SwiftUI

@main
struct HijackOverlayHelperApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            MenuBarLabel(model: model)
        }

        Window("Hijack Overlay Helper", id: "settings") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
    }
}

/// The menu bar icon. It is the one view that is always alive, so it lends its `openWindow` to the model.
struct MenuBarLabel: View {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Image(systemName: model.menuIcon)
            .onAppear {
                model.openSettings = {
                    openWindow(id: "settings")
                    NSApp.activate()
                }
            }
    }
}

struct SessionPicker: View {
    @Bindable var model: AppModel

    var body: some View {
        Picker("Session", selection: $model.sessionName) {
            // The saved session stays selectable while Audio Hijack is closed or the session is renamed.
            if model.selected == nil {
                Text(model.sessionName.isEmpty ? "None" : model.sessionName).tag(model.sessionName)
            }
            ForEach(model.state?.sessions ?? []) { session in
                Text(session.name).tag(session.name)
            }
        }
    }
}

struct MenuView: View {
    var model: AppModel

    var body: some View {
        if model.state == nil {
            Text("Audio Hijack is not running")
        }
        ForEach(model.state?.running ?? []) { session in
            Text("Running: \(session.name)")
        }
        Button(model.sessionActionTitle, action: model.toggleSession)
            .disabled(model.sessionName.isEmpty && model.runningCount == 0)
        Button(model.active?.micDisabled == true ? "Unmute Microphone" : "Mute Microphone", action: model.toggleMic)
            .disabled(model.active?.micDisabled == nil)
        SessionPicker(model: model)
        Divider()
        Button(model.overlay.shown ? "Hide Overlay" : "Show Overlay") { model.overlay.shown.toggle() }
        Button("Check for Updates…") { model.updater.check() }
            .disabled(!model.updater.started)
        Button("Settings…") { model.openSettings() }
        Button("Quit") { NSApp.terminate(nil) }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        @Bindable var overlay = model.overlay
        @Bindable var updater = model.updater
        @Bindable var reports = model.reports
        Form {
            Section("Audio Hijack") {
                SessionPicker(model: model)
                Picker("Microphone block", selection: $model.blockName) {
                    // The saved block stays selectable while Audio Hijack is closed or the session lacks it.
                    ForEach(Array(Set((model.selected?.blocks ?? []) + [model.blockName])).sorted(), id: \.self) { Text($0).tag($0) }
                }
                if let selected = model.selected, selected.micDisabled == nil {
                    Text("“\(selected.name)” has no block named “\(model.blockName)”.").foregroundStyle(.orange)
                }
                if model.state == nil {
                    Text("Open Audio Hijack to list its sessions.").foregroundStyle(.secondary)
                }
            }
            Section("Overlay") {
                Toggle("Show overlay while the session runs", isOn: $overlay.shown)
                Picker("Position", selection: $overlay.slot) {
                    ForEach(OverlaySlot.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Center next to a Dock on the side", isOn: $overlay.respectDock)
                Text("Off: the center positions sit in the middle of the display, under the notch. On: in the middle of the space the Dock leaves free.")
                    .font(.footnote).foregroundStyle(.secondary)
                Picker("Sound level from", selection: $model.levelDevice) {
                    // The saved device stays selectable while it is unplugged.
                    ForEach(Array(Set(LevelMeter.deviceNames + [model.levelDevice])).sorted(), id: \.self) { Text($0).tag($0) }
                }
            }
            Section("Hotkeys") {
                LabeledContent("Start or stop session") { HotkeyRecorder(hotkey: $model.sessionHotkey) }
                LabeledContent("Mute or unmute microphone") { HotkeyRecorder(hotkey: $model.micHotkey) }
                LabeledContent("Show or hide overlay") { HotkeyRecorder(hotkey: $model.overlayHotkey) }
            }
            Section {
                Toggle("Check for updates automatically", isOn: $updater.checksAutomatically)
                    .disabled(!updater.started)
                LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
            }
            Section {
                Toggle("Send anonymous error reports", isOn: $reports.enabled)
                    .disabled(!reports.available)
                Text("Crashes, hangs and failed commands go to Sentry (EU), without your name, the name of this Mac or your files.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        try? enabled ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                        launchAtLogin = SMAppService.mainApp.status == .enabled
                    }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        // In the Dock only while this window is open.
        .onAppear { NSApp.setActivationPolicy(.regular) }
        .onDisappear { NSApp.setActivationPolicy(.accessory) }
    }
}
