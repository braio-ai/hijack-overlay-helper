import Foundation

enum HijackAction: String, Encodable {
    case status, toggleSession, toggleMic
}

struct HijackState: Codable, Equatable {
    struct Session: Codable, Equatable, Identifiable {
        var name: String
        var running: Bool
        /// nil: the session has no block with the configured name.
        var micDisabled: Bool?
        /// The names of the session's blocks, for the block picker. Unnamed blocks are left out.
        var blocks: [String] = []
        var id: String { name }
    }

    var sessions: [Session]
}

/// Builds the JavaScript that Audio Hijack runs when it opens an `.ahcommand` file.
/// Every script ends by writing the state of all sessions to `stateFile`: Audio Hijack has no other way to answer.
enum HijackScript {
    private struct Config: Encodable {
        var action: HijackAction
        var session: String
        var block: String
        var out: String
    }

    static func source(action: HijackAction, session: String, block: String, stateFile: String) -> String {
        let config = Config(action: action, session: session, block: block, out: stateFile)
        // JSON is a valid JavaScript literal, so names with quotes need no escaping of our own.
        let json = String(decoding: (try? JSONEncoder().encode(config)) ?? Data("{}".utf8), as: UTF8.self)
        return "(function () {\nconst cfg = \(json);\n\(body)\n})();\n"
    }

    private static let body = #"""
    const mic = s => (s ? s.blockWithName(cfg.block) : null);
    const target = app.sessionWithName(cfg.session);
    if (cfg.action === "toggleSession" && target) {
      if (target.running) {
        target.stop();
      } else {
        target.start();
        const b = mic(target);
        if (b) b.disabled = false;
      }
    }
    if (cfg.action === "toggleMic") {
      const b = mic(target);
      if (b) {
        const mute = !b.disabled;
        // Every session, so the microphone stays muted when another session starts.
        app.sessions.forEach(s => { const x = mic(s); if (x) x.disabled = mute; });
      }
    }
    const state = { sessions: app.sessions.map(s => {
      const b = mic(s);
      const blocks = [...new Set(s.blocks.map(x => x.name).filter(n => n))];
      return { name: s.name, running: s.running, micDisabled: b ? b.disabled : null, blocks };
    }) };
    const q = t => "'" + t.replace(/'/g, "'\\''") + "'";
    // Written to a temporary file and moved: the app must never read half a state.
    app.runShellCommand("printf %s " + q(JSON.stringify(state)) + " > " + q(cfg.out + ".tmp")
      + " && mv " + q(cfg.out + ".tmp") + " " + q(cfg.out));
    """#
}
