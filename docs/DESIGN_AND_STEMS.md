# Native design and local audio separation

## Design references applied

- [GPUI Kit design guide skill](https://github.com/longbridge/gpui-kit/blob/main/skills/gpui-kit-design-guides/references/design-guides.md): consistent spacing, hierarchy by proximity, semantic color, compact controls in data-heavy views, and a readable distinction between actions and status.
- [Apple Human Interface Guidelines for macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos): preserve native window chrome, use familiar file-selection behavior, keyboard access, and a dedicated workspace suited to complex desktop tasks.
- [egui / eframe](https://github.com/emilk/egui): retain the tested Rust UI foundation rather than replace it with a web view or rewrite the app solely for aesthetics.

Cadence 0.3 implements these principles through a shared Arrangement timeline, a compact native toolbar, a single main attachment action, local progress feedback, actual peak-derived waveforms, standard file selection and drag/drop, labeled mute/solo controls and a clear distinction between source and separated playback. The AI panel remains available without crowding the main analysis workspace.

## Model and privacy

The default feature integrates [demucs-rs v0.3.5](https://github.com/nikhilunni/demucs-rs/tree/v0.3.5), pinned to commit `805d6f72ede20282832ac78c634e8767716c0b21`. It uses Burn (native Rust inference) with Metal/WGPU on macOS and NdArray for Linux verification. Autotuning is not enabled. The separation model is [HTDemucs six-stem](https://github.com/facebookresearch/demucs), with converted weights from the upstream project's documented [Hugging Face repository](https://huggingface.co/set-soft/audio_separation). The exact snapshot, byte size and SHA-256 are pinned in code; the first attachment downloads approximately 55 MB into a local model cache. Model weights and source audio are never committed. The upstream implementation is Apache-2.0; the referenced converted weights are marked MIT and retain their upstream terms.

Attachments are decoded locally with Symphonia. The original mix is available inside Cadence as soon as decoding succeeds, even while separation proceeds. The model estimates vocals, drums, bass, guitar, piano and other; it cannot perfectly recover every arbitrary instrument. All stems share their timing, and controls mute/solo or change gain in the callback rather than rerendering a track. The original is retained for A/B comparison. Only the attached audio is processed, never fetched from external music services.

For a private instrumental preview, click Instrumental or mute vocals. Right-click a stem’s row label to adjust gain or export it as a WAV using the native save dialog. Attachments up to six minutes are supported in this alpha; processing speed depends on device and initial model loading. No Python runtime or paid AI is required for separation. The local model may take time and consume compute; cancel stops future chunks. Failed inference never produces invented stems, and the original remains available.

## Credential handling

Cadence uses dedicated macOS Keychain items (service `com.defendresolutions.cadence.studio`, accounts `openrouter`, `openai`, `xai`) and per-provider environment variables. Keys are not in source or project files. A user can enter a masked key and explicitly choose to save it to Keychain. Qwen and Studio require no key. The OpenRouter dropdown lists actual discovered models; OpenAI/Grok names available through OpenRouter are clearly billed to that provider, not the user's chat subscriptions.
