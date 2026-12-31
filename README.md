# Hijack Overlay Helper

A macOS menu bar app for [Audio Hijack](https://rogueamoeba.com/audiohijack/). It starts and stops one session, mutes and unmutes its microphone block, and shows the state in an overlay. It replaces Shortcuts and notifications.

- Menu bar only: the app is in the Dock only while its settings window is open.
- Three system-wide hotkeys: start or stop the session (⌃⌥⌘H), mute or unmute the microphone (⌃⌥⌘M), show or hide the overlay (⌃⌥⌘O). Change them in the settings.
- Mute applies to the block with the configured name ("Input Mic") in every session, so it survives a switch to another session.
- A change made in Audio Hijack itself appears within 3 seconds.

## Overlay

A floating row of glass pieces above every window and Space:

- the microphone bubble: click to mute or unmute;
- the capsule: a live wave of the sound and the session time. Click to shrink the overlay to the bubble and a short wave, click again to open it. When small, it opens for 2 seconds whenever the status changes;
- the action bubble: start or stop the session.

Drag it anywhere by any piece. It remembers the place, and the edge nearest to the side of the screen stays put when it opens and shrinks. Right-click for the menu: mute, start or stop, pick the session, shrink, reset the position, hide. A hidden overlay comes back from the menu bar icon, with the hotkey, or when a session starts.

The wave is the sound level of the device the session plays into ("Hijack Mic", set in the settings). macOS asks for microphone access for it. The overlay turns orange when the microphone is on and no sound arrives for 5 seconds.

## Requirements

- macOS 27 and Xcode 27.
- Audio Hijack 4.3 or newer, with "Allow execution of external scripts" on in its settings.

## Build and run

Open `HijackOverlayHelper.xcodeproj` in Xcode and run, or:

```sh
xcodebuild test -project HijackOverlayHelper.xcodeproj -scheme HijackOverlayHelper -derivedDataPath build
open build/Build/Products/Debug/HijackOverlayHelper.app
```

The build is signed to run locally. A Developer ID signature and notarization are not set up yet.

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
