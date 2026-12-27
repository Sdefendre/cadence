# Security policy

## Reporting a vulnerability

Do not open a public issue for a suspected vulnerability or an exposed credential. Use a private GitHub security advisory for this repository when available. Include the affected Cadence version, a minimal reproduction, impact, and any suggested mitigation. Do not include live keys, user audio, or private project files.

## Security boundaries

Cadence keeps provider keys in a private local settings directory and excludes them from project packages, logs, prompts, and source control. Remote provider requests send the user instruction and compact project metadata. They do not send audio files, stems, local source paths, or private key files.

The main app is a hardened macOS application. It runs outside the App Sandbox so it can launch an installed Codex CLI for the ChatGPT provider. Audio Unit extension targets remain sandboxed. Treat the local Qwen endpoint as trusted local software because it receives the instruction and project metadata when selected.

Remote provider actions are proposals that require review before Cadence applies their tool calls. Direct local commands and MCP actions use the same project edit and undo paths as the interface.

## Recording sources

Music library search is local. Internet Archive receives online search terms and requests for selected files. The download tool accepts short-lived selection IDs, checks CC0 metadata, and limits MP3 downloads to 50 MB. No agent can pass an arbitrary download URL to this tool. Keep the external MCP server off unless you trust the client. Never share its access token.
