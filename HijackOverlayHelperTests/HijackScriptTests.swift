import Foundation
import JavaScriptCore
import Sentry
import Testing
@testable import HijackOverlayHelper

/// Runs the real script against a fake Audio Hijack and returns the state it reports.
private func run(_ action: HijackAction, session: String = "It's A", in context: JSContext) throws -> HijackState {
    context.evaluateScript(HijackScript.source(action: action, session: session, block: "Input Mic", stateFile: "/tmp/o'k/state.json"))
    #expect(context.exception == nil)
    let command = try #require(context.evaluateScript("app.command").toString())
    #expect(command.hasSuffix(#" > '/tmp/o'\''k/state.json.tmp' && mv '/tmp/o'\''k/state.json.tmp' '/tmp/o'\''k/state.json'"#))
    // The shell would turn '\'' back into a quote.
    let json = command.dropFirst("printf %s '".count).components(separatedBy: "' > ")[0].replacingOccurrences(of: #"'\''"#, with: "'")
    return try JSONDecoder().decode(HijackState.self, from: Data(json.utf8))
}

private func fakeAudioHijack() -> JSContext {
    let context = JSContext()!
    context.evaluateScript(#"""
    function session(name, block) {
      return { name, running: false, block,
        get blocks() { return [this.block && Object.assign(this.block, { name: "Input Mic" }), { name: "Recorder" }, { name: "Recorder" }, { name: null }].filter(Boolean); },
        start() { this.running = true; }, stop() { this.running = false; },
        blockWithName(n) { return n === "Input Mic" ? this.block : null; } };
    }
    var app = {
      sessions: [session("It's A", { disabled: true }), session("B", { disabled: false }), session("C", null)],
      sessionWithName(n) { return this.sessions.find(s => s.name === n) || null; },
      runShellCommand(c) { this.command = c; }
    };
    """#)
    return context
}

@Test func statusReportsEverySession() throws {
    let state = try run(.status, in: fakeAudioHijack())
    #expect(state.sessions == [
        .init(name: "It's A", running: false, micDisabled: true, blocks: ["Input Mic", "Recorder"]),
        .init(name: "B", running: false, micDisabled: false, blocks: ["Input Mic", "Recorder"]),
        // Unnamed blocks and repeated names are left out.
        .init(name: "C", running: false, micDisabled: nil, blocks: ["Recorder"]),
    ])
}

@Test func toggleSessionStartsUnmutedThenStops() throws {
    let context = fakeAudioHijack()
    var state = try run(.toggleSession, in: context)
    #expect(state.sessions[0] == .init(name: "It's A", running: true, micDisabled: false, blocks: ["Input Mic", "Recorder"]))
    #expect(state.sessions[1].running == false)
    state = try run(.toggleSession, in: context)
    #expect(state.sessions[0].running == false)
}

@Test func toggleMicFollowsSelectedSessionInEverySession() throws {
    let context = fakeAudioHijack()
    var state = try run(.toggleMic, in: context)
    #expect(state.sessions.map(\.micDisabled) == [false, false, nil])
    state = try run(.toggleMic, in: context)
    #expect(state.sessions.map(\.micDisabled) == [true, true, nil])
}

@Test func severalRunningSessionsActAsOne() throws {
    let context = fakeAudioHijack()
    // "B" was started in Audio Hijack itself, with its microphone on; the selected "It's A" is muted and stopped.
    context.evaluateScript("app.sessions[1].start()")
    var state = try run(.toggleMic, in: context)
    // On in a running session means on: the toggle mutes, though the selected session was muted already.
    #expect(state.sessions.map(\.micDisabled) == [true, true, nil])

    context.evaluateScript("app.sessions[0].start(); app.sessions[0].block.disabled = false")
    state = try run(.status, in: context)
    #expect(state.running.map(\.name) == ["It's A", "B"])
    // One microphone on, one muted: the overlay shows "on".
    #expect(state.active(selected: "B") == .init(name: "B", running: true, micDisabled: false, blocks: ["Input Mic", "Recorder"]))
    state = try run(.toggleMic, in: context)
    #expect(state.active(selected: "B")?.micDisabled == true)

    // Stop leaves nothing running, and does not start the selected session on the way.
    state = try run(.toggleSession, session: "C", in: context)
    #expect(state.running.isEmpty)
    #expect(state.active(selected: "C") == .init(name: "C", running: false, micDisabled: nil, blocks: ["Recorder"]))
    #expect(state.active(selected: "missing") == nil)
}

@Test func unknownSessionChangesNothing() throws {
    let context = fakeAudioHijack()
    _ = try run(.toggleSession, session: "missing", in: context)
    let state = try run(.toggleMic, session: "missing", in: context)
    #expect(state.sessions.map(\.running) == [false, false, false])
    #expect(state.sessions.map(\.micDisabled) == [true, false, nil])
}

@Test func commandsWaitForAudioHijackToStart() {
    let start = Date(timeIntervalSince1970: 0)
    let loading = HijackState(sessions: [])
    let ready = HijackState(sessions: [.init(name: "A", running: false, micDisabled: true)])
    var pending = PendingCommands()
    pending.add(.toggleSession, now: start)
    pending.add(.toggleSession, now: start + 1)
    pending.add(.toggleMic, now: start + 1)
    // An answer without the session: Audio Hijack is still loading, nothing is lost.
    var taken = pending.take(for: loading, selected: "A", now: start + 2)
    #expect(taken == [])
    // Each command goes out once, also after a second press and a second answer.
    taken = pending.take(for: ready, selected: "A", now: start + 3)
    #expect(taken == [.toggleSession, .toggleMic])
    taken = pending.take(for: ready, selected: "A", now: start + 4)
    #expect(taken == [])
    var expired = pending.expire(now: start + 100)
    #expect(!expired)

    // Too late: the session must not start by surprise.
    pending.add(.toggleSession, now: start)
    expired = pending.expire(now: start + 29)
    #expect(!expired)
    taken = pending.take(for: ready, selected: "A", now: start + 30)
    #expect(taken == [])
    expired = pending.expire(now: start + 30)
    #expect(expired)
    #expect(pending.isEmpty)
}

@Test func overlayStatusFollowsSessionAndSilence() {
    func status(running: Bool, mic: Bool?, quiet: Bool) -> OverlayStatus {
        OverlayStatus(session: .init(name: "A", running: running, micDisabled: mic), quiet: quiet)
    }
    #expect(OverlayStatus(session: nil, quiet: true) == .stopped)
    #expect(status(running: false, mic: false, quiet: true) == .stopped)
    #expect(status(running: true, mic: false, quiet: false) == .live)
    #expect(status(running: true, mic: false, quiet: true) == .quiet)
    // Silence is expected when muted: it must not read as a lost signal.
    #expect(status(running: true, mic: true, quiet: true) == .muted)
    #expect(status(running: true, mic: nil, quiet: true) == .noBlock)
    #expect(LevelMeter.level(decibels: -.infinity) == 0)
    #expect(LevelMeter.level(decibels: -60) == 0)
    #expect(LevelMeter.level(decibels: -25) == 0.5)
    #expect(LevelMeter.level(decibels: 3) == 1)
}

@Test func overlaySlotsFollowTheDockSetting() {
    // A 1728-point display with a menu bar on top and a 90-point Dock on the right.
    let screen = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let visible = CGRect(x: 0, y: 0, width: 1638, height: 1079)
    let size = CGSize(width: 116, height: 48)
    func centre(_ slot: OverlaySlot, dock: Bool) -> CGPoint {
        slot.centre(screen: screen, visible: visible, size: size, respectDock: dock)
    }
    // Off: under the notch. On: in the middle of what the Dock leaves.
    #expect(centre(.topCenter, dock: false) == CGPoint(x: 864, y: 1039))
    #expect(centre(.topCenter, dock: true) == CGPoint(x: 819, y: 1039))
    // The side slots never go under the Dock.
    #expect(centre(.bottomRight, dock: false) == CGPoint(x: 1564, y: 40))
    #expect(centre(.topLeft, dock: false) == CGPoint(x: 74, y: 1039))

    func nearest(_ x: CGFloat, _ y: CGFloat) -> OverlaySlot {
        .nearest(to: CGPoint(x: x, y: y), screen: screen, visible: visible, size: size, respectDock: false)
    }
    #expect(nearest(900, 700) == .topCenter)
    #expect(nearest(100, 300) == .bottomLeft)
    #expect(nearest(1500, 900) == .topRight)
}

@Test func reportsCarryNoNames() {
    let event = Event()
    event.user = User(userId: "someone")
    event.serverName = "Someones-Mac"
    event.context = ["device": ["name": "Someone's Mac", "model": "Mac16,1"]]
    let frame = Frame()
    frame.package = "/Users/someone/Applications/HijackOverlayHelper.app/Contents/MacOS/HijackOverlayHelper"
    event.stacktrace = SentryStacktrace(frames: [frame], registers: [:])
    let exception = Exception(value: "No such file: /Users/someone/x", type: "NSError")
    event.exceptions = [exception]

    let scrubbed = ErrorReports.scrub(event, home: "/Users/someone")
    #expect(scrubbed.user == nil)
    #expect(scrubbed.serverName == nil)
    #expect(scrubbed.context?["device"]?["name"] == nil)
    #expect(scrubbed.context?["device"]?["model"] as? String == "Mac16,1")
    #expect(frame.package == "~/Applications/HijackOverlayHelper.app/Contents/MacOS/HijackOverlayHelper")
    #expect(exception.value == "No such file: ~/x")
}
