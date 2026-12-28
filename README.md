# Cadence

Record, edit and mix audio and MIDI on your Mac. **AI Producer** sits beside the timeline, where you can ask for a new track, change an arrangement or separate a recording into stems.

![Cadence workstation with AI Producer and Mixer](media/cadence-workstation-promo.png)

## Make an instrumental mix

1. Drop an MP3 or WAV onto the timeline, or use the paperclip to choose a file.
2. Select the region and type **Split into stems and mute vocals**. Cadence creates separate tracks for drums, bass, vocals and other instruments. For separate guitar and piano tracks too, type **Split into six stems and mute vocals** or choose **6 stems** in **Track › Split into Stems…**. The original region stays in place, muted for comparison.
3. Use the one-click **Original**, **Instrumental** (no vocal stem), and **All Stems** controls at the left of the track list to compare without splitting again or changing faders. They replace the **Tracks** label when the selected region, a selected stem, or the project’s only complete stem stack can be identified. Narrow track headers show icons with hover help.
4. Try **Solo drums** or **Solo vocals**. Choose a comparison again to clear solos for that split. Undo an edit with ⌘Z.
5. Save the session as a `.cadencestudio` package. Bounce a mix when you need a single audio file.

Use **Play Original** to hear the source while the split runs. To save one part, right-click its track header and choose **Export Stem WAV…**, or ask AI Producer to “Export the vocal stem as a WAV.” The Save dialog lets you choose where it goes. The file contains the original separated audio, even if the stem is muted.

![Cadence showing an instrumental mix with six editable stems](media/cadence-stems.png)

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

The first build downloads the four- and six-stem HTDemucs models and verifies both SHA-256 checksums. The build script signs the app for your Mac. You can also open [the Xcode project](macOS/Cadence.xcodeproj) and select the **Cadence** scheme. See the [build guide](macOS/README.md) for signing and testing details.

## AI Producer and privacy

Apple Intelligence and local Qwen run on your Mac. ChatGPT through Codex, OpenRouter, OpenAI and Grok receive the prompt exactly as you typed it plus a neutral, compact project summary when you ask them for a proposal. Project, recording and local-path names are replaced with aliases in that summary. Review changes from these services and Qwen before applying them. A reviewed multi-edit proposal is staged first, then commits as one undo step or makes no change. Common commands such as **Mute vocals**, **Show mixer**, and the named stem comparisons run locally.

Audio files and stems stay on the Mac. Online searches send your query to Internet Archive. API keys can be saved as private, per-user plaintext files outside the repository. See [security and privacy](SECURITY.md) for details.

## Documentation

- [User manual](macOS/Docs/Manual/README.md)
- [AI Producer and external agents](macOS/Docs/Manual/11-ai-agents.md)
- [Contributing and testing](CONTRIBUTING.md)
- [GNU GPL v3](LICENSE) and [source credits](macOS/NOTICE)
