# 11. Making Music with AI Agents

Cadence can let an AI agent work in your song with you. You describe what you want in plain words ("a 16-bar lo-fi groove in D minor with a walking bass", "make the chorus lift more", "mix this and bounce it"), and the agent builds it in the open project window while you watch. You can play it, change anything by hand, or undo what the agent did.

There are two ways to do this:

- **AI Producer** is built in at the right of the window. It supports Apple Intelligence on this Mac, your local Qwen server, a signed-in ChatGPT subscription through Codex CLI, and OpenRouter, OpenAI, or Grok API providers.
- **An agent over MCP**, such as Claude Code, connects from outside. It takes a few minutes to set up and uses a much larger model, so it can build and mix a whole song from one request.

This chapter covers AI Producer first, then explains what an MCP agent can do, how to connect one, and how to work with it.

## AI Producer

Choose **View › Show AI Producer** (⌃⌘A), or click the **AI Producer** button in the control bar. The panel opens at the right of the window.

Type what you want and press Return, for example:

- "Set the tempo to 96 and the key to A minor"
- "Lay out Intro, Verse, Chorus, Verse, Chorus, Outro"
- "Add a Drummer that plays every section"
- "Put a reverb on the Piano track"

AI Producer works in the song in front of you with the same tools an MCP agent uses. While it works, the panel shows what it is doing. Under each reply it lists the actions it took or proposes. Use ⌘Z to undo an edit. An approved batch appears as **AI Producer Edits** in the Edit menu. Click the stop button to stop a request, and clear the conversation whenever you want a fresh start.

Apple Intelligence keeps the most recent exchange for a follow-up such as "make it louder." Name tracks and sections as they appear in the window when a request could be ambiguous.

**Choose a model:** use the provider button beside the chat field. Apple Intelligence needs to be enabled in **System Settings › Apple Intelligence & Siri**. Qwen connects only to the local server at `127.0.0.1:8080`. ChatGPT uses the Codex CLI signed in with your ChatGPT subscription. OpenRouter defaults to `deepseek/deepseek-v4.1-flash-1214`. OpenAI and Grok use their respective API keys.

**Set a default on this Mac.** Select a provider and model, then click **Make Default**. New and reopened projects start with that selection. You can try other models in the current window without changing your default. To switch back to local processing, choose Apple Intelligence and click **Make Default** again.

**Privacy:** Apple Intelligence and Qwen stay local. For ChatGPT and API providers, Cadence sends your instruction exactly as you wrote it and a compact neutral project summary needed for the request. Project, recording and local-path names in that summary become aliases. Short IDs, positions, kinds and controls remain so a proposal can target the open project. It does not send audio files, stems, local source paths, or your private API key file.

**Good to know:**

- **Direct controls stay local.** Commands such as "Show mixer," "Mute vocals," "Split into stems and mute vocals," "Play," and "Undo" use Cadence controls without calling a provider.
- **Review remote proposals.** Qwen, ChatGPT and API providers show their proposed tool calls. Click **Apply** to make the changes. A multi-edit proposal runs against a staged copy first, then commits as one undo step only when every edit succeeds. A failure or stale proposal changes nothing.
- **Keep transport and file work separate.** Ask separately for **Play**, **Stop**, **Undo**, **Redo**, **Save**, search, import, **Studio Action**, **Seek**, **Set Panel**, or **Bounce**. Cadence refuses to combine one of these with a multi-edit proposal, preventing a half-applied project change around an outside action.
- **Check what happened.** The list under a reply shows the actions. Look and listen, then undo if it is not what you wanted.
- **Keep keys private.** Cadence stores provider keys as mode-600 plaintext files under `~/Library/Application Support/Cadence Studio/Private/`. It does not use Keychain and never places a key in a project.
- For bigger jobs (writing parts note by note, mixing a whole song, mastering and bouncing it), connect an agent over MCP as described below.

## Separate and compare a recording

Select an audio region and type **Split into six stems and mute vocals** for a local split including guitar and piano. **Split into stems and mute vocals** uses the four-stem model. Type **Original mix**, **Instrumental** or **All stems** to compare the existing split. These shortcuts work offline. For a proposal that includes more edits, try “Split this into six stems, mute the vocals and add two recording tracks.”

During the split, click **Play Original** to listen. Afterward, try **Solo vocals**, then **Instrumental**. Cadence clears the solo on the split and restores the backing tracks.

To save one part, ask “Export the vocal stem as a WAV.” Review **Export Stem WAV** on its own. The `export_stem` tool accepts a track reference and opens a Save dialog. You choose the destination. Cancelling leaves the project unchanged. The tool cannot supply a path.

The same tools are available to agents. The optional boolean arguments to `split_stems` default to false. Omit `region` for the selected clip. The `compare_stem_mix` tool accepts `original`, `instrumental` or `allStems` for `mode` and reuses existing tracks.

```text
/split_stems {"sixStems":true,"muteVocals":true}
/compare_stem_mix {"mode":"original"}
```

## Find and import recordings

Use the magnifying glass in AI Producer to search. For a local song, try “Search Music for Rain”. The app checks for playable audio in your Music library and its standard media folders. Streaming and protected items cannot be imported. For a recording in a different location, use the paperclip.

For online material, try “Search CC0 for beach ambience”. Cadence sends the query to Internet Archive. The results show each item’s title and creator. Choose **Download** to import the first eligible MP3 in that item, up to 50 MB. An item can have several files. A search match may have no compatible file. Check the uploader’s attribution and the recording’s suitability before releasing a mix.

Choose **Import**, **Download**, or type “Import 1” to use the first result. The imported region is selected on a new track. Type “Split into stems and mute vocals” to keep the instrumental mix. You can unmute the vocals at any time.

### Set up a recording session with DeepSeek

Select a full mix, choose OpenRouter’s DeepSeek 1214 model and ask “Split the track, mute the vocals and add new tracks.” Review the split and both **Create Track** actions together, then click **Apply** once. Cadence stages the complete plan, then separates the mix on your Mac, mutes the original clip and vocal stem, and leaves drums, bass and other instruments playing. The entire successful plan is one undo step; if any command cannot finish, no staged project edit is applied.

When you ask for extra tracks without a number, DeepSeek defaults to proposing two. You can specify a different count, type or names in the same message.

Ask for “Split into six stems” when you need guitar and piano in addition to drums, bass, other and vocals. For an already completed split, type **Original mix**, **Instrumental**, or **All stems** to switch the existing stack locally without running separation again or moving faders.

## What it is

An AI agent is a program that uses an AI model to carry out tasks by calling *tools*. Cadence offers tools for making music through **MCP** (the Model Context Protocol), a standard way for agents to use apps. Claude Code, Claude Desktop and many other agents speak it.

When you switch it on, Cadence runs a small MCP server on your Mac. An agent that connects to it can:

- **Read the song**: tempo, key, sections, chords, tracks, regions and notes.
- **Set up the song**: tempo, time signature, key and key changes, the cycle, Arrangement sections, markers and the Chord track.
- **Write and arrange**: create tracks with any sound from the Library, write notes into regions, transform and quantize them, copy, move, split and join regions, reorder tracks, and cut, insert or repeat a stretch of the whole song (as the section commands do).
- **Use your sound libraries**: if you've added libraries in **Settings › Libraries**, an agent can search their instruments (a sampled grand piano, strings, a SoundFont preset) and play them on tracks, find loops by instrument, key, tempo and genre and add them to the song (fitted to its tempo and key, as dragging from the Loop Browser does), and give the Convolution Reverb an impulse response.
- **Use the session players**: add the Drummer and the Bass and Keyboard players to sections, change their style and settings, or ask for a new take (see [Chapter 5](05-session-players.md)).
- **Mix**: set levels, pan, mute and solo; add effects and change their settings and presets, and the settings of an instrument or MIDI effect plug-in; send tracks to an aux with a reverb; draw automation; add MIDI effects such as the Arpeggiator (see [Chapter 7](07-mixing-and-automation.md) and [Chapter 8](08-instruments-effects-midi-fx.md)).
- **Listen, in its way**: an agent can't hear, so it can *measure* the mix instead. It renders the song (faster than real time, nothing is played) and gets its loudness, peaks, stereo width and tonal balance compared with a typical finished master, for the whole song and each section.
- **Finish**: master the song with Cadence Mastering's Analyze Whole Song, bounce it to an audio file, and save.
- **Play and stop** the song, so you can listen to what it made.

An agent works on the song in the **frontmost project window**. If no song is open, it asks you to open one.

## Is it safe?

- The server is **off** until you switch it on in Settings.
- Only programs on **your Mac** can connect, and only with a secret **token** that you give them.
- Every change an agent makes is a normal edit, one per step. The Edit menu names them, such as **Undo Agent: Add Drummer**, so you can always undo.
- Agents can't open or delete files. They can save the open song, and their bounces go only to **Music › Cadence › Bounces**.
- From your sound libraries, agents see only the library names and the names, folders and tags of the sounds in them, as the Loop Browser shows them. A loop an agent adds is copied into the song, exactly as when you drag it in.
- What an agent reads of your song (its notes, names, structure and measurements) goes to the AI service the agent uses, such as Anthropic for Claude. Cadence doesn't send your audio. An agent that can read files on your Mac, as Claude Code can, could still open a bounced file, so keep to agents you trust.

## Setting it up

### Switching on the server

1. Choose **Cadence › Settings…** (⌘,) and click **Agents**.
2. Turn on **Let AI agents make music in Cadence**. The **Status** line changes to **Ready for agents**.

The server listens on port **7327**. If another app already uses that port, the status says so; type another number in **Port**.

### Connecting Claude Code

Claude Code is Anthropic's agent for the Terminal. If you don't have it, install it first, for example with Homebrew: `brew install --cask claude-code`. Then run `claude` once and sign in.

1. In **Settings › Agents**, click **Copy Setup Command**.
2. Open **Terminal**, paste the command and press Return. It adds Cadence to Claude Code with your token.
3. Open a song in Cadence.
4. In Terminal, run `claude` and ask for something, such as "Make a 16-bar lo-fi groove in Cadence".

### Connecting other agents

Other MCP agents need two things from **Settings › Agents**: the **Address** (`http://127.0.0.1:7327/mcp`) and the **Token**, sent as the header `Authorization: Bearer <token>`. Click **Copy** next to the token to copy it.

Agents that can only start a program rather than connect to an address, such as Claude Desktop, can use a bridge such as `mcp-remote`. In Claude Desktop, choose **Settings › Developer › Edit Config** and add:

```json
{
  "mcpServers": {
    "cadence": {
      "command": "npx",
      "args": ["-y", "mcp-remote", "http://127.0.0.1:7327/mcp",
               "--header", "Authorization: Bearer YOUR_TOKEN"]
    }
  }
}
```

### A new token

Click **New Token** to make a new secret, for example if you shared a setup command by mistake. Agents set up with the old token stop working until you set them up again.

## Working with an agent

### Seeing it work

While an agent is connected, a small badge with its name appears in the control bar, next to the LCD. It glows while the agent is working. Hold the pointer over it to see what it did last. The Settings window's **Status** line also lists the connected agents.

### Asking well

Agents do best when you say what you're after musically and leave the clicking to them:

- **Start broad, then refine.** "A gentle indie-folk song, about two minutes, in G" is a good start. Then: "the verse drums are too busy", "give the chorus a brighter keys part", "end with the intro again".
- **Name things the way the song does.** "The Bass Player track", "the second chorus", "bar 17".
- **Ask it to listen.** "Analyze the mix: is the chorus louder than the verse?" makes the agent measure rather than guess.
- **Point it at your libraries.** "Use the Steinway from my Logic library for the piano", "find a funky bass loop near this tempo", "put the verse vocal in a small room": agents search libraries when asked, and otherwise reach for the built-in sounds.
- **Play it yourself.** The agent can press play, but only you can hear whether it works. Tell it what you think.

### Built-in starting points

Agents that support MCP *prompts* list Cadence's ready-made requests (in Claude Code, type `/` to see them):

| Prompt | What it does |
| --- | --- |
| **Sketch a Song** | Builds a whole song from a style and mood: sections, chords, drums, bass, keys, a melody and a rough mix. |
| **Arrange This Idea** | Turns what's in the song now (a loop or a few bars) into a full arrangement. |
| **Write a Melody** | Writes a melody over the chords of a section, on a new track. |
| **Mix and Master** | Balances the mix, adds EQ, compression and a shared reverb, checks it with Analyze Mix, masters it and bounces it. |

The agent can also read this manual, so you can ask it how a feature works.

### How agents describe music

You don't need to know this to use an agent, but it helps to read what it says:

- Positions are **bar:beat**: "5:3" is beat 3 of bar 5.
- Note lengths are in beats: 1 is a quarter note, 0.5 an eighth.
- Note names put middle C at **C3**, as Cadence's Piano Roll and Logic do, so an agent's notes have the names you see. If you'd rather agents use scientific names (middle C is **C4**), choose it in **Settings › Agents › Middle C is**. An agent picks up the change when it next connects.

## Tips and limitations

- **Undo what you don't like.** Each agent step is one undo, so ⌘Z takes back the last thing it did. You can also ask the agent to undo.
- **You can keep working.** Edit, play and mix while an agent is connected. It reads the song afresh each time, so it sees your changes.
- **The frontmost window.** If you have several songs open, the agent works on the one in front. Bring the right one forward before asking.
- **Plug-in windows.** If a plug-in's window is open while an agent changes the plug-in, close and reopen the window to see the new settings.
- **What agents can't do yet**: record audio, edit audio regions in detail (Flex, takes, comping), freeze tracks, or import files from outside your sound libraries. Ask them to tell you when you need to do something by hand.
- **MCP is unchanged.** The separate-request and staged-proposal rules above apply to AI Producer’s reviewed remote proposals. An MCP client continues to call Cadence tools individually, with its normal tool result and undo behavior.
- **Measurements aren't ears.** Analyze Mix tells an agent where a mix stands against a typical master, which is a good guide, not a verdict. Trust your ears.
