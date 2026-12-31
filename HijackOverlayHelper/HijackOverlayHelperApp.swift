import ServiceManagement
import SwiftUI

@main
struct HijackOverlayHelperApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(systemName: model.menuIcon)
        }

        Window("Hijack Overlay Helper", id: "settings") {
            SettingsView(model: model)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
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
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if model.state == nil {
            Text("Audio Hijack is not running")
        }
        Button(model.selected?.running == true ? "Stop Session" : "Start Session", action: model.toggleSession)
            .disabled(model.sessionName.isEmpty)
        Button(model.selected?.micDisabled == true ? "Unmute Microphone" : "Mute Microphone", action: model.toggleMic)
            .disabled(model.selected?.micDisabled == nil)
        SessionPicker(model: model)
        Divider()
        Button("Settings…") {
            openWindow(id: "settings")
            NSApp.activate()
        }
        Button("Quit") { NSApp.terminate(nil) }
    }
}

struct SettingsView: View {
    @Bindable var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        Form {
            Section("Audio Hijack") {
                SessionPicker(model: model)
                TextField("Microphone block", text: $model.blockName)
                if model.state == nil {
                    Text("Open Audio Hijack to list its sessions.").foregroundStyle(.secondary)
                }
            }
            Section("Overlay") {
                Picker("Position", selection: $model.overlayPosition) {
                    ForEach(OverlayPosition.allCases) { Text($0.rawValue).tag($0) }
                }
                Picker("Sound level from", selection: $model.levelDevice) {
                    // The saved device stays selectable while it is unplugged.
                    ForEach(Array(Set(LevelMeter.deviceNames + [model.levelDevice])).sorted(), id: \.self) { Text($0).tag($0) }
                }
            }
            Section("Hotkeys") {
                LabeledContent("Start or stop session") { HotkeyRecorder(hotkey: $model.sessionHotkey) }
                LabeledContent("Mute or unmute microphone") { HotkeyRecorder(hotkey: $model.micHotkey) }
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
        .onAppear {
            NSApp.setActivationPolicy(.regular)
            model.settingsOpen = true
        }
        .onDisappear {
            NSApp.setActivationPolicy(.accessory)
            model.settingsOpen = false
        }
    }
}
