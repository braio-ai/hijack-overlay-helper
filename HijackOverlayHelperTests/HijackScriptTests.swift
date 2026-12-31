import Foundation
import JavaScriptCore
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
        .init(name: "It's A", running: false, micDisabled: true),
        .init(name: "B", running: false, micDisabled: false),
        .init(name: "C", running: false, micDisabled: nil),
    ])
}

@Test func toggleSessionStartsUnmutedThenStops() throws {
    let context = fakeAudioHijack()
    var state = try run(.toggleSession, in: context)
    #expect(state.sessions[0] == .init(name: "It's A", running: true, micDisabled: false))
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

@Test func unknownSessionChangesNothing() throws {
    let context = fakeAudioHijack()
    _ = try run(.toggleSession, session: "missing", in: context)
    let state = try run(.toggleMic, session: "missing", in: context)
    #expect(state.sessions.map(\.running) == [false, false, false])
    #expect(state.sessions.map(\.micDisabled) == [true, false, nil])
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

@MainActor @Test func overlayStaysInsideTheScreen() {
    let area = CGRect(x: 100, y: 50, width: 1500, height: 900)
    func clamp(_ x: CGFloat, _ y: CGFloat) -> CGPoint { OverlayController.clamped(CGPoint(x: x, y: y), to: area) }
    #expect(clamp(700, 400) == CGPoint(x: 700, y: 400))
    // 116 x 48 pill, 8 points from the edges.
    #expect(clamp(0, 0) == CGPoint(x: 166, y: 82))
    #expect(clamp(5000, 5000) == CGPoint(x: 1534, y: 918))
}
