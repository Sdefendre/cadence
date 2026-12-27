# Cadence

Record, edit and mix audio and MIDI on your Mac. **AI Producer** sits beside the timeline, where you can ask for a new track, change an arrangement or separate a recording into stems.

![Cadence workstation with AI Producer and Mixer](media/cadence-workstation-promo.png)

## Make an instrumental mix

1. Drop an MP3 or WAV onto the timeline, or use the paperclip to choose a file.
2. Select the region and type **Split into stems and mute vocals**. Cadence creates separate tracks for drums, bass, vocals and other instruments. The original region stays in place, muted for comparison.
3. Try **Solo drums**, **Show mixer** or **Add an audio track called Room Mic**. Undo an edit with ⌘Z.
4. Save the session as a `.cadencestudio` package. Bounce a mix when you need a single audio file.

## Work in detail

- Capture takes, edit timing and pitch, arrange sections and automate a mix.
- Write and adjust notes in the piano roll, edit patterns and work with session players.
- Route sends and inserts, load Audio Units and edit the master output.
- Control the current project through AI Producer or the optional local MCP server.

![Cadence Piano Roll with MIDI note velocities](media/cadence-piano-roll-promo.png)

## Find a recording

Use the magnifying glass in the composer. **Music on this Mac** searches local, unprotected recordings. **Online · CC0** searches Internet Archive for recordings marked CC0. Choose a result to add it to a new track. An Apple Music subscription alone does not supply an editable audio file.

## Build on macOS

The current build targets macOS 27 on Apple silicon. Use Xcode 27.3 with its command-line tools installed. From the repository root, run

```sh
make build
open build/Build/Products/Release/Cadence.app
```

The first build downloads and verifies the local stem model. The build script signs the app for your Mac. You can also open [the Xcode project](macOS/Cadence.xcodeproj) and select the **Cadence** scheme. See the [build guide](macOS/README.md) for signing and testing details.

## AI Producer and privacy

Apple Intelligence and local Qwen run on your Mac. ChatGPT through Codex, OpenRouter, OpenAI and Grok receive your prompt and project metadata when you ask them for a proposal. Review changes from these services and Qwen before applying them. Common commands such as **Mute vocals** and **Show mixer** run locally.

Audio files and stems stay on the Mac. Online searches send your query to Internet Archive. API keys can be saved as private, per-user plaintext files outside the repository. See [security and privacy](SECURITY.md) for details.

## Documentation

- [User manual](macOS/Docs/Manual/README.md)
- [AI Producer and external agents](macOS/Docs/Manual/11-ai-agents.md)
- [Contributing and testing](CONTRIBUTING.md)
- [GNU GPL v3](LICENSE) and [source credits](macOS/NOTICE)
