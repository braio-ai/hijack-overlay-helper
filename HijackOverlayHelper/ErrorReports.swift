import Foundation
import Observation
import Sentry

/// The only place that talks to Sentry. Reports are on until the person turns them off in the
/// settings, and never sent from a debug build. `SentryDSN` in Info.plist names the project.
@MainActor @Observable
final class ErrorReports {
    /// False in a debug build or a build without a DSN: the switch in the settings is then off.
    let available: Bool
    var enabled: Bool { didSet { UserDefaults.standard.set(enabled, forKey: "errorReports"); apply() } }
    @ObservationIgnored private var sent: Set<String> = []

    init() {
        #if DEBUG
        available = false
        #else
        available = !Self.dsn.isEmpty
        #endif
        enabled = UserDefaults.standard.object(forKey: "errorReports") as? Bool ?? true
        apply()
    }

    /// Reports a failure the app found itself. Each message once per launch: the poll repeats every 3 seconds.
    func report(_ message: String) {
        guard sent.insert(message).inserted else { return }
        // Does nothing while the SDK is not started.
        SentrySDK.capture(message: message)
    }

    private static var dsn: String { Bundle.main.infoDictionary?["SentryDSN"] as? String ?? "" }

    private func apply() {
        guard available, enabled else {
            if SentrySDK.isEnabled { SentrySDK.close() }
            return
        }
        guard !SentrySDK.isEnabled else { return }
        SentrySDK.start { options in
            options.dsn = Self.dsn
            options.sendDefaultPii = false
            // No swizzling: the SDK watches no network, file or window activity of the app.
            options.enableSwizzling = false
            options.enableAutoBreadcrumbTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableNetworkTracking = false
            options.enableCaptureFailedRequests = false
            options.enableAutoPerformanceTracing = false
            options.enableAutoSessionTracking = false
            options.enableCrashHandler = true
            options.enableAppHangTracking = true
            options.beforeSend = { Self.scrub($0) }
        }
    }

    /// Removes what names the person or the Mac: the user, the host and device name, and the home folder in paths.
    nonisolated static func scrub(_ event: Event, home: String = NSHomeDirectory()) -> Event {
        event.user = nil
        event.serverName = nil
        event.context?["device"]?["name"] = nil
        let mask = { (text: String) in text.replacingOccurrences(of: home, with: "~") }
        let stacks = [event.stacktrace] + (event.exceptions ?? []).map(\.stacktrace) + (event.threads ?? []).map(\.stacktrace)
        for frame in stacks.compactMap({ $0 }).flatMap(\.frames) {
            frame.package = frame.package.map(mask)
            frame.fileName = frame.fileName.map(mask)
        }
        for exception in event.exceptions ?? [] { exception.value = exception.value.map(mask) }
        for image in event.debugMeta ?? [] { image.codeFile = image.codeFile.map(mask) }
        return event
    }
}
