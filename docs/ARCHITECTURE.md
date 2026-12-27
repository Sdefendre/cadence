# Architecture

Cadence is a Rust desktop app. egui/eframe owns the native window and UI; cpal drives CoreAudio on macOS. The project model is independent of the presentation layer and network providers.

- `session.rs`: session, instruments, per-bar 16-step clips, local WAV references and undo history.
- `project.rs`: versioned, self-contained .cadence archives with a JSON manifest, lossless stem audio, and imported WAVs. A background operation atomically publishes new saves. Opening restores the audio and mixer settings without separation, including for legacy projects with adjacent audio folders.
- `audio.rs`: stereo synthesis, velocity, scale-degree pitch, per-track pan/gain, mute/solo, sample resampling, swing, WAV export and playback cursor. The background worker renders session tracks. Playback mixes that buffer with the live attachment lanes at the same sample position, then applies master gain. The stereo export uses the same mix.
- `ai.rs`: provider-specific credentials and endpoints, model discovery, structured tool proposals, transaction validation and safe application. Remote calls transmit symbolic session metadata and prompts, never the source-file path or audio bytes.
- `main.rs`: DAW arrangement, step editor, piano roll, mixer, model dropdown, chat panel and user-approved edits.

## Edit flow

The AI proposes a bounded batch of structured actions. The app validates it against the exact session snapshot, previews it and applies only after user approval. A stale proposal cannot overwrite a newer session. Undo restores the original session. API errors do not silently switch providers. Imported audio is read locally during rendering.

## Technical verification

The Rust build on the cloud passed 19 tests, including the original-WAV import/export and a mock local HTTP tool call. The native macOS playback and UI checks are separate gates. No paid provider inference was performed.

## Privacy and limitations

Credentials are never serialized into project JSON; provider keys are held in memory, dedicated macOS Keychain items, or supplied by that provider's environment variable. OpenAI and Grok require official API credentials/eligible plan credits; direct subscription login is not yet implemented. Older JSON projects may reference local WAV files. Saving to .cadence embeds those tracks.

Native audio is currently macOS only. The Linux build supports editing and export, useful for verification. This alpha uses a pre-rendered playback buffer rather than a live plugin graph. Future work: real-time clip edits during playback, audio trimming, beat-aligned stretch, multitrack recording, automation, MIDI controllers, and plugin hosting.
