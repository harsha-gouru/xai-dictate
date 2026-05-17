# DISCLAIMER

## Status

xAIDictate is a **personal research / hobby project**, published as-is under the MIT license for educational reference. It is:

- **Not production-grade software.** It has not been audited, hardened, or tested at scale.
- **Not officially distributed.** No App Store listing, no notarized binary. You build it from source.
- **Not affiliated with xAI, Anthropic, OpenAI, Wispr Flow, Superwhisper, or Apple Inc.** "Wispr Flow" and "Superwhisper" are referenced only as descriptions of the user-experience pattern this project follows. xAI's Speech-to-Text API is a third-party service you must independently sign up for.
- **Not affiliated with Apple.** "Speech", "AVFoundation", "Carbon", "Cocoa" and the macOS APIs used here are documented public APIs.

## Privacy

xAIDictate runs entirely on your machine. **No telemetry, no analytics, no remote servers operated by this project.** Specifically:

- Your **API key** is stored at `~/.config/xai-dictate/api_key` with `0600` permissions, or read from the `XAI_API_KEY` environment variable. It is never logged, never transmitted anywhere except the xAI STT endpoint you configured.
- Your **audio recording** is captured via `AVAudioEngine` and stored as a temporary `.wav` file. With the xAI backend, the file is uploaded to `https://api.x.ai/v1/stt` for transcription, then deleted from disk. With the **Apple on-device** backend, the audio never leaves your Mac (transcription happens via Apple's local `Speech` framework).
- A local **SQLite log** at `~/.config/xai-dictate/log.db` stores raw and final transcripts for your reference. Delete it any time. It is never transmitted.

What the app *can* do because of its permissions:
- **Microphone**: record while you hold the hotkey
- **Accessibility / Input Monitoring**: detect the global hotkey (`CGEventTap`)
- **Clipboard**: temporarily put the transcribed text on the clipboard to paste it at the cursor (original clipboard is restored after 250 ms)

If you don't trust the code, read `Sources/main.swift` — the entire app is one ~1,400-line Swift file. No dependencies. No package manager. What you see is what runs.

## Third-party services and data

- **xAI STT API** (`api.x.ai/v1/stt`): when you use the xAI backend, your audio is uploaded to xAI for transcription. You are subject to xAI's [Privacy Policy](https://x.ai/legal/privacy-policy) and [Terms of Service](https://x.ai/legal/terms-of-service). This project does not modify, log, or intercept that request beyond sending the audio you recorded.
- **Apple Speech framework**: the on-device backend uses Apple's local Speech Recognition. Subject to Apple's privacy terms.

If you switch between backends, audio routing changes accordingly. There is no fallback that silently sends your data anywhere else.

## No warranty

Provided **"as is"**, with no warranty of any kind. See [LICENSE](LICENSE). The authors are not responsible for transcription accuracy issues, API charges from your xAI account, accidental dictation captures, or any other consequences arising from your use of this software.

## Recommended alternatives if you want polish

- **[Superwhisper](https://superwhisper.com/)** — paid macOS dictation app, polished UX, multiple backends
- **[Wispr Flow](https://wisprflow.ai/)** — paid macOS dictation, AI-aware formatting
- **macOS built-in Dictation** — free, on-device, less flexible

xAIDictate exists mainly as a **demonstration that the whole pattern fits in ~1,400 lines of Swift with zero dependencies**. For daily use, the alternatives above are more robust.
