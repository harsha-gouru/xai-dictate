# xAIDictate

Native macOS menubar app. Hold **Right Option** anywhere → speak → release → text
is pasted at the cursor via xAI STT. Same UX as Wispr Flow / Superwhisper, ~140 KB
binary, zero runtime dependencies.

## How it works (the answer to "why not Karabiner?")

- **Global hotkey:** `CGEventTap` on `kCGEventFlagsChanged` for keycode 61 (right_option). No driver, no kext — just Accessibility permission.
- **Recording:** `AVAudioEngine.inputNode.installTap` → `AVAudioFile` (PCM16 WAV at hardware sample rate).
- **Transcription:** `URLSession` multipart POST to `https://api.x.ai/v1/stt` with `language=en&format=true`.
- **Formatting + history:** detect the frontmost app, apply lightweight app-aware formatting, and store raw/final transcripts in the local SQLite log.
- **Paste:** save `NSPasteboard` → set new string → post synthetic `⌘V` via `CGEvent` → restore clipboard after 250 ms.

That's the whole recipe. Every "hold-key-to-dictate" app on macOS uses this stack.

## Build

```sh
cd ~/Developer/xai-dictate-app
make build           # produces build/xAIDictate.app
make install         # optional: copies to /Applications
open build/xAIDictate.app
```

## First run

1. Launch the app. A `🎙` icon appears in the menu bar.
2. Menu bar → **Set API Key…** → paste your xAI key. Saved to `~/.config/xai-dictate/api_key`.
3. First time you hold Right Option, macOS will prompt:
   - **Accessibility** (to observe the keypress + synthesize `⌘V`) — grant it, then relaunch.
   - **Microphone** (to record) — grant it.
4. Menu bar → **Settings…** lets you control formatting, HUD, and start-sound behavior.

## Usage

- **Hold Right Option** → icon turns `● REC`.
- **Release** → icon shows `⋯` while transcribing → text appears at cursor.
- Works in any app (Slack, Mail, Safari, iMessage, Terminal, Xcode…).
- Recordings under ~0.2 s are discarded (prevents accidental taps).
- Menu bar → **Show Recent Dictations…** shows the last raw/final transcript pairs with target app and STT latency.

## Change the hotkey

Edit `Sources/main.swift`, line 7:

```swift
let HOTKEY_KEYCODE: CGKeyCode = 61     // right_option
```

Common alternatives (see `<HIToolbox/Events.h>`):

| Key | Code |
|-----|------|
| right_option | 61 |
| right_command | 54 |
| caps_lock | 57 |
| F13 | 105 |
| F14 | 107 |
| F19 | 80 |

For modifier keys the tap reads `.flagsChanged`; for regular keys it reads press state differently — current code handles modifiers. If you pick a non-modifier key, switch the event mask to `.keyDown | .keyUp`.

## Files

- `Sources/main.swift` — all logic (~270 lines)
- `Info.plist` — `LSUIElement`, `NSMicrophoneUsageDescription`
- `Makefile` — swiftc → bundle → ad-hoc codesign (so permissions persist)
- `build/xAIDictate.app` — the output bundle

## Troubleshooting

- **"Accessibility permission required" on launch** — System Settings → Privacy & Security → Accessibility → toggle `xAIDictate` on.
- **Key works but nothing gets pasted** — clipboard wasn't populated, usually means STT failed. Check Console.app for `xAI STT` NSLog lines.
- **Paste lands in the wrong app** — macOS pastes into whatever is frontmost when the key is *released*. Click the target text field before releasing Right Option.
- **Rebuilding wipes the Accessibility grant** — ad-hoc signing means macOS sees the rebuilt binary as "different." Toggle the Accessibility entry off and on after each `make build`, or install once to `/Applications` and iterate via `make install`.
