# AI producer tools

Select Qwen, Studio, OpenRouter, OpenAI or Grok. In the AI panel's Settings, configure the model identifier and the appropriate credential. Use Refresh Model List to query available models. No requests are made automatically when switching providers.

OpenRouter defaults to `deepseek/deepseek-v4.1-flash-1214`. Put the key in the masked settings field, or use the `OPENROUTER_API_KEY` environment variable when starting Cadence. Keys can be stored in Cadence’s dedicated macOS Keychain from Settings; provider-specific credentials remain separate from T3 Code. OpenAI uses `OPENAI_API_KEY`; Grok uses `XAI_API_KEY`. See their official APIs for billing.

## Schema

The model proposes one `edit_session` batch, with a short reply and actions. All bar and step references are one-based; track references are stable IDs in the current session snapshot.

| Action | Required / optional parameters |
|---|---|
| audio | standalone action with current numeric id and command object, e.g. `{"kind":"solo","stem":"vocals"}` or `{"kind":"seek","seconds":12}`. Apply checks the attachment again. |
| set_title | title |
| set_tempo | bpm (60–200) |
| set_length | bars (2–32) |
| set_key | root (0–11), minor |
| set_swing | swing (0.50–0.72) |
| set_master | gain (0–1) |
| add_track | instrument, name; pattern?, fill? |
| remove_track | track |
| rename_track | track, name |
| set_mixer | track; gain?, pan?, mute?, solo?, octave? |
| set_clip | track, bar, pattern |
| clear_clip | track, bar |
| copy_clip | track, from, to |
| set_step | track, bar, step, note, velocity |
| transport | play?, looping?, bar? |

Synth note patterns use exactly sixteen characters. Percussion uses x; melodic clips use scale degrees 1–9; rests use dots. A null note clears a step. Unknown actions, invalid indices, external file paths, oversized batches and stale session snapshots are rejected. Audio file import/export is a direct user action; the model cannot read arbitrary files or invoke shell commands.

Examples:
- "Write an original 120 BPM house groove and add a syncopated bass."
- "Copy the clip on bass from bar 1 into bar 3, reduce its gain and pan the pluck slightly right."
- "Make the tempo 92 BPM and play from bar 4."

Cadence is built to edit original or user-provided materials, not recreate copyrighted recordings from titles or references.
