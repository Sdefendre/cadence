# Security policy

## Reporting a vulnerability

Do not open a public issue for a suspected vulnerability or an exposed credential. Use a private GitHub security advisory for this repository when available. Include the affected Cadence version, a minimal reproduction, impact, and any suggested mitigation. Do not include live keys, user audio, or private project files.

## Security boundaries

Cadence keeps provider keys in a private local settings directory and excludes them from project packages, logs, prompts, and source control. Remote provider requests send the instruction exactly as the person typed it and a compact, neutral project summary. Project, recording and local-path names in that summary are replaced by neutral aliases. The summary preserves only the short identifiers, positions, kinds and controls required to make a proposal. This applies to ChatGPT through Codex, OpenRouter, OpenAI and Grok. They do not receive audio files, stems, local source paths, or private key files. Qwen receives the same request structure but only through its local endpoint.

The main app is a hardened macOS application. It runs outside the App Sandbox so it can launch an installed Codex CLI for the ChatGPT provider. Audio Unit extension targets remain sandboxed. Treat the local Qwen endpoint as trusted local software because it receives the instruction and project metadata when selected.

Remote provider actions are proposals that require review before Cadence applies their tool calls. Multi-edit proposals run first against an isolated staged project and commit as one undo step only if every edit succeeds. A failed or stale proposal changes nothing. Operations outside a project edit—play, stop, undo, redo, save, search, import, `studio_action`, seek, panel changes and bounce—must be requested separately from a multi-edit proposal. Direct local commands and MCP actions use their established project edit and undo paths; this producer proposal boundary does not change MCP behavior.

## Recording sources

Music library search is local. Internet Archive receives online search terms and requests for selected files. The download tool accepts short-lived selection IDs, checks CC0 metadata, and limits MP3 downloads to 50 MB. No agent can pass an arbitrary download URL to this tool. Keep the external MCP server off unless you trust the client. Never share its access token.
