# Cadence

Cadence has two local macOS editions in this repository.

- [Native Cadence](macOS/README.md) is the full Swift macOS workstation. It has the Logic-style arrange window, recording, mixer, stem separation, Audio Units, and the AI Producer sidebar.
- The Rust edition below is the earlier lightweight pattern and audio arrangement studio. The original Blood prototype is unchanged.

## Rust edition

## Run on macOS

Requires Rust stable and the macOS command-line developer tools. From the project directory:

```sh
cargo build --locked -j 1
cargo run --locked -j 1
```

A standalone executable is under target/debug/cadence. The app uses native egui rendering and CoreAudio via cpal; no browser, JavaScript, Blood runtime, or Python is required. Linux builds allow editor/exports and tests, but live audio playback is only implemented on macOS in this version.

### Producer workflow

- Add synth tracks, click a bar to create or select its own 16-step clip, right click clips or track headers to clear/duplicate/remove. Per-bar patterns are independently editable.
- Edit notes, velocity and octave in the step editor or piano roll. Use gain, pan, mute, solo and master controls in the mixer. Tempo, length, key and swing affect synthesis.
- Play, pause, stop, loop and seek by clicking the bar ruler. Playback renders the current session on a worker; edits during playback apply on the next Play. Space toggles transport if a text field isn't focused; Command-Z / Shift-Command-Z undo/redo.
- Project Files: save or open projects, import user-provided mono or stereo WAV audio as an audio track at the selected bar, export 44.1 kHz stereo PCM WAV. A .cadence file contains the tracks, imported WAVs, stems, and mix settings. Move or share that single file. Older .cadence.json projects can still be opened with their .audio folders and saved as a new .cadence file. Imported samples are not sent to AI services. Use + Attach audio to separate a local MP3 or WAV. There is no reconstruction-from-song-title feature.
- AI Producer: select a provider and model, type an instruction, review the validated tool-call proposal, then Apply. The AI can add/remove/rename tracks, edit/copy/clear individual clips and notes, edit mixer, tempo, key, swing, master and length, or control play/stop, loop and seek. All session edits are transactional and undoable. If the session changes while the AI is working, the stale proposal cannot overwrite it.

## Rust model support

| Provider | Setup / route |
|---|---|
| Studio | Offline deterministic original-pattern composer. No network. |
| Qwen | Default local `http://127.0.0.1:8080/v1`, `Qwen3.5-9B-Abliterated-Q6_K`. Existing OpenAI-compatible server; no key. Function tools when supported, structured JSON fallback for local model servers that reject function tooling. |
| OpenRouter | `OPENROUTER_API_KEY` or enter session-only key in Settings. Default `deepseek/deepseek-v4.1-flash-1214`, plus model discovery. |
| OpenAI | `OPENAI_API_KEY`, official Responses API. Eligible ChatGPT Pro/Business users may activate linked API credits separately; a subscription is not an API key. |
| Grok | `XAI_API_KEY`, official xAI Responses API. Direct SuperGrok/X subscription authentication is not wired; API billing applies. |

Credentials stay segregated by provider in memory, provider-specific environment variables, or the app’s dedicated macOS Keychain items; never saved into sessions. Selecting a remote provider does not send any requests by itself. Refresh model list uses the provider metadata endpoint; Ask sends the prompt and symbolic session metadata and neutral local playback state, not audio files or local source paths. No automatic paid fallback. Subscription authentication requires the provider's supported integration and is not represented as working if unavailable.

## Rust tests and limitations

```sh
cargo test --locked
cargo run --locked -- --bounce /tmp/cadence-original-preview.wav
```

The starter synth sketch is original procedural material. No copyrighted recordings are bundled. This is a functional first producer-oriented alpha, not a full commercial DAW: live recording, plugin hosting, automation envelopes, true non-destructive sample trimming/time-stretching, MIDI device input, and per-track effects are not yet implemented. Earlier 0.3 checks verified a structured tempo change with DeepSeek via OpenRouter and a response from local Qwen. Direct OpenAI and xAI and live remote Stem Lab commands remain unverified. The optional verification command below makes a live, potentially billable request.

## Developer docs

- [Architecture and verification](docs/ARCHITECTURE.md)
- [AI provider configuration and edit tools](docs/AI_TOOLS.md)

### Attached audio and stems

Use + Attach audio, the + beside the Producer composer, or drag an MP3 or WAV into Cadence. The original waveform starts at bar 1 on the Arrangement grid. When local separation finishes, the six aligned stems appear as individual tracks. Play, seek, and loop all tracks together. Use the stem row’s mute or solo buttons and right-click its label for gain or WAV export. Project Files exports the full stereo mix. Saving keeps the original audio, separated stems, active mix, and each stem’s mute, solo, and gain. Opening restores these directly from disk. Try “play original”, “seek to 0:30”, “separation status”, “mute vocals”, “solo drums” or “pause”. These commands run locally. Provider proposals require Apply. Source audio remains on the device. [Design and separation details](docs/DESIGN_AND_STEMS.md).

On macOS, API keys may be stored using the masked Settings field and Save to macOS Keychain. The app reads its own provider-specific Keychain entries. OpenRouter also offers eligible OpenAI and Grok models; those requests are billed by OpenRouter.

To verify a configured provider with a small synthetic tool-call request (this uses provider inference and may incur charges):
```sh
cargo run --locked -- --verify-provider openrouter
```
