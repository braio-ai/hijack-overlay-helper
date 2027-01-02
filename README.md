# Hijack Overlay Helper

![A hotkey starts the Audio Hijack session and the overlay appears; it turns red when the microphone is muted, and it can be dragged to six positions](https://github.com/user-attachments/assets/969b4117-2af5-47e5-bb79-e71807343ca6)

A macOS menu bar app for [Audio Hijack](https://rogueamoeba.com/audiohijack/). It starts and stops one session, mutes and unmutes its microphone block, and shows the state in an overlay. It replaces Shortcuts and notifications.

- Menu bar only: the app is in the Dock only while its settings window is open.
- Three system-wide hotkeys: start or stop the session (⌃⌥⌘H), mute or unmute the microphone (⌃⌥⌘M), show or hide the overlay (⌃⌥⌘O). Change them in the settings.
- The session and its microphone block are picked from lists in the settings. Mute applies to the block with that name ("Input Mic" by default) in every session, so it survives a switch to another session.
- A command given while Audio Hijack is closed launches it and runs once it is ready. If it is not ready in 30 seconds, the app beeps and drops the command.
- A change made in Audio Hijack itself appears within 3 seconds.

## Overlay

One small glass capsule above every window and Space, on screen only while the session runs:

- a green dot and a moving wave: the sound goes out;
- a red dot and a flat wave: the microphone is muted;
- orange: the microphone is on and no sound has arrived for 5 seconds.

It follows whatever runs, also a session started in Audio Hijack itself. With several sessions running it shows their number in place of the dot, and the microphone counts as on when it is on in any of them. Mute then mutes all of them, and "stop" stops all of them.

Click it to mute or unmute. Right-click for the menu: mute, start or stop, pick the session, pick the position, hide.

It sits in one of six positions: the corners and the middle of the top and the bottom. Drag it and the six positions appear on the screen; it lands in the nearest one and stays there after a restart. The position is also in the settings. With a Dock on the side, the middle positions sit under the notch; the setting "Center next to a Dock on the side" moves them to the middle of the space the Dock leaves free. A hidden overlay comes back from the menu bar icon, with the hotkey, or when a session starts.

The wave is the sound level of the device the session plays into ("Hijack Mic", set in the settings). macOS asks for microphone access for it.

## Error reports

On by default; "Send anonymous error reports" in the settings turns them off. Crashes, hangs and failed commands go to [Sentry](https://sentry.io) (EU region). A report holds the app and macOS version, the Mac model and the stack trace. It holds no user name, no name of the Mac and no home folder path. A build from Xcode sends nothing.

## Requirements

- macOS 27 and Xcode 27.
- Audio Hijack 4.3 or newer, with "Allow execution of external scripts" on in its settings.

## Build and run

Open `HijackOverlayHelper.xcodeproj` in Xcode and run, or:

```sh
xcodebuild test -project HijackOverlayHelper.xcodeproj -scheme HijackOverlayHelper -derivedDataPath build
open build/Build/Products/Debug/HijackOverlayHelper.app
```

Builds are signed with the Apple Development certificate of team G292C8CN3X. Without it, add `CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=` to the command. Releases are signed with Developer ID and notarized.

## Updates

An installed app checks the [releases](https://github.com/braio-ai/hijack-overlay-helper/releases) of this repository once a day through [Sparkle](https://sparkle-project.org) and installs a new version by itself. "Check for Updates…" in the menu checks at once; the settings turn the daily check off. A build from Xcode never updates itself.

To publish a release, on the owner's Mac, from an up-to-date `main`:

```sh
scripts/release 0.2.0
```

It builds the app, signs it with Developer ID, has Apple notarize it, signs the archive with the Sparkle key from the login Keychain, uploads the debug symbols to Sentry with `sentry-cli`, tags the commit and creates the GitHub release. `DRY_RUN=1 scripts/release 0.2.0` does everything except the tag, the symbols and the GitHub release; it still sends the app to Apple for notarization.

Once per Mac, save an App Store Connect API key of team G292C8CN3X for the notarization in the Keychain:

```sh
xcrun notarytool store-credentials hijack-overlay-helper --key <AuthKey.p8> --key-id <key id> --issuer <issuer id>
```

Issue forms need the `Bug`, `Feature`, and `Task` issue types in the GitHub organization.

## Context7

Agents in this project read library documentation through the Context7 MCP server.
The repository holds neither the server nor a key: each person connects it once, for all their projects.

1. Add the server:

   ```sh
   claude mcp add --scope user --transport http context7 https://mcp.context7.com/mcp/oauth
   ```

2. In Claude Code run `/mcp`, select `context7`, then **Authenticate**, and sign in to Context7 in the browser.
3. Check: `claude mcp get context7` shows `Status: ✔ Connected`.

On a machine without a browser, use a key from <https://context7.com/dashboard> instead:
`claude mcp add --scope user --transport http context7 https://mcp.context7.com/mcp --header "Authorization: Bearer YOUR_API_KEY"`.
Never put the key in this repository.

## License

Proprietary, see [LICENSE](LICENSE).
