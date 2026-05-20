# Realtime Translating

A macOS menu-bar voice translator that runs **entirely locally**. Hold **Fn**, speak, and a floating capsule HUD shows the live transcript and a streaming translation. Release Fn and the translation is pasted into whatever app you have focused (Slack, Messages, browser, …).

- **Speech-to-text**: Apple `SFSpeechRecognizer`, on-device, no model download.
- **Translation**: [Ollama](https://ollama.com) (defaults to `qwen2.5:7b`).
- **No cloud calls, no API keys.**
- macOS 14+ on Apple Silicon, LSUIElement app (menu bar only, no Dock).

## Prerequisites

```bash
# 1. Xcode command-line tools
xcode-select --install

# 2. Ollama + the translation model
brew install ollama
ollama serve            # leave running in a terminal, or `brew services start ollama`
ollama pull qwen2.5:7b  # ~4.7 GB; or `gemma3:4b` / `qwen2.5:3b` for speed
```

## Build & run

```bash
make build                # swift build -c release
make bundle               # produces .build/release/RealtimeTranslating.app
make install              # copies into /Applications
```

After first launch macOS will prompt for **Microphone**, **Speech Recognition**, **Accessibility**, and **Input Monitoring** permissions. The last two are required so the app can:

- listen for the Fn key globally via a `CGEventTap` (Input Monitoring + Accessibility),
- synthesize Cmd-V to paste the translation (Accessibility).

You may need to launch the app once, grant the permissions in System Settings, then quit and relaunch.

## Usage

- **Hold Fn**, speak, release.
- Source language defaults to *Auto (zh / en)* — the first recognizer to produce confident text wins.
- Target language defaults to the opposite of the detected source.
- Menu bar globe icon shows the current state and lets you pin source/target languages or toggle "paste on release".

## Settings (menu bar)

- **Source language**: Auto / English / 简体中文 / 繁體中文 / 日本語 / 한국어
- **Target language**: same options (defaults to Auto = opposite of source)
- **Hotkey**: Fn / Right ⌥ Option / Right ⌘ Command / Right ⌃ Control
- **Paste on release**: when off, the HUD just shows the translation
- **Ollama model**: live submenu populated from `/api/tags` (refreshes when the menu opens). Pick any locally installed model.
- **Show History…**: opens a window listing past translations. Each row is selectable text plus a one-click copy button. Persisted at `~/Library/Application Support/RealtimeTranslating/history.json` (capped at 500 entries).

## Architecture

```
 Fn down            partial transcripts       streaming tokens
[CGEventTap] -> [AVAudioEngine] -> [SFSpeechRecognizer] -> [Ollama /api/generate]
                      |                  |                       |
                      └ RMS ──┐          └─ source text          └─ translation
                              ▼          ▼                       ▼
                          [Capsule HUD: waveform + source + translation]
                                          |
                                          ▼ (on Fn up, if enabled)
                              [IME-safe clipboard + Cmd-V into focused app]
```

See `Sources/RealtimeTranslating/` for module breakdown:

| File | Purpose |
| --- | --- |
| `App.swift` | `@main`, NSApplication accessory bootstrap |
| `AppController.swift` | Wires every module together |
| `HotkeyMonitor.swift` | CGEventTap for the Fn modifier (suppressed to block emoji picker) |
| `AudioCapture.swift` | AVAudioEngine input tap + RMS publisher |
| `SpeechService.swift` | On-device SFSpeechRecognizer (single or dual-lane auto-detect) |
| `TranslatorService.swift` | URLSession.bytes NDJSON streaming from Ollama |
| `HUDWindow.swift` / `HUDView.swift` / `Waveform.swift` | Capsule HUD panel |
| `PasteInjector.swift` / `InputSource.swift` | IME-safe clipboard + Cmd-V |
| `MenuBarController.swift` | NSStatusItem + menus |
| `Settings.swift` | UserDefaults persistence |

## Caveats

- macOS 14+ on Apple Silicon. (Intel may work but is untested.)
- The Fn-key tap requires Accessibility + Input Monitoring permission. If the tap silently fails, double-check both lists in System Settings → Privacy & Security.
- First Ollama call has cold-start latency; subsequent translations are fast (sub-second for short utterances on M-series chips with `qwen2.5:7b`).
- The bundle is ad-hoc signed by default. For distribution, set `SIGN_ID="Developer ID Application: …"` and rerun `make bundle`.
