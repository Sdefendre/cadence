# Cadence

Cadence is the full macOS music workstation in this repository. License and source notices are in [NOTICE](NOTICE). Cadence adds the AI Producer sidebar and workstation controls to the native music-production workflow.

## What is included

The app provides the arrange window, piano roll, real-time mixer, recording and takes, Audio Unit instruments and effects, loop and sound libraries, Flex and Smart Tempo editing, bounces, project templates, an MCP server, and local four- or six-stem separation. The AI Producer is open by default at the right edge. It can inspect the selection and workspace, create and edit tracks and regions, control playback and panels, operate mixer and effects, work with markers and sections, start supported file operations, run local stem separation and stem comparison, mute vocals, set clip gain and fades, and perform supported editor and transport actions. All app edits use the same undo system as the interface.

AI Producer's Tool menu is also a visible list of the tools it can call. Some actions still deliberately show a standard macOS file chooser or require hardware permissions, such as choosing a source recording or microphone.

## Models in the AI Producer

Choose the provider button in the chat composer. Click **Make Default** to remember the provider and model for new windows and future launches on this Mac. Other selections affect only the current window. A fresh installation starts with Apple Intelligence.

<img src="../media/cadence-producer-default.png" alt="AI Producer model settings with the Make Default button" width="347">

Selecting a provider sends nothing. A model refresh requests a catalog. Online recording searches send the query to Internet Archive. Sending an instruction sends the instruction exactly as typed and a neutral compact project summary: project, recording and local-path names are aliases, while short IDs, positions, kinds and controls remain available for a proposal. It does not upload audio files, stems, source paths, or the private key file. This applies to ChatGPT, Qwen and connected providers. Qwen’s endpoint remains local.

| Provider | Connection |
| --- | --- |
| Apple Intelligence | On-device on a supported Mac. Changes run immediately through the app's tools. |
| Qwen | A local OpenAI-compatible server at `http://127.0.0.1:8080/v1/chat/completions`. The default model is `Qwen3.5-9B-Abliterated-Q6_K`. No API key. |
| ChatGPT | The installed Codex CLI, signed in with your ChatGPT subscription. Cadence asks it for a structured proposal using a restricted, temporary read-only process. It uses no OpenAI API key and does not silently fall back to API billing. |
| OpenRouter | Uses the saved OpenRouter key. The default model is `deepseek/deepseek-v4.1-flash-1214`. OpenRouter usage and pricing apply. |
| OpenAI | Uses an OpenAI API key and the Responses API. API usage and pricing apply. |
| Grok | Uses an xAI API key and the Responses API. API usage and pricing apply. |

Qwen, ChatGPT, OpenRouter, OpenAI, and Grok return a proposed set of tool calls for review. A multi-edit proposal is evaluated against a staged project and, if every step succeeds and the live project is still current, commits as one undoable edit. Otherwise it makes no change. **Play**, **Stop**, **Undo**, **Redo**, **Save**, search, import, **Studio Action**, **Seek**, **Set Panel**, **Export Stem WAV**, and **Bounce** must each be requested separately from a multi-edit proposal. Direct chat shortcuts such as “Show mixer,” “Mute vocals,” “Split into stems and mute vocals,” “Original mix,” “Instrumental,” “All stems,” “Play,” and “Undo” stay local and work without a model request. This proposal rule does not change MCP’s existing one-tool-call-at-a-time behavior.

## Local API keys

Cadence does not use Keychain. It reads its own private key files from `~/Library/Application Support/Cadence Studio/Private/`, such as `openrouter.key`. Each file is regular, owned by your macOS account, and mode `0600`. The directory is mode `0700`. Keys are never written into project packages, app resources, preferences, source control, prompts, or logs.

These are plaintext files readable by processes running as your macOS account. Protect your account and do not copy that directory into a project, backup shared with others, or a Git repository. You can replace a provider key in the Producer settings. Cadence writes it into this private directory.

## Projects and formats

New projects use the `.cadencestudio` macOS document package. The previous pattern editor used a separate archive format. Keep that editor for opening its projects. A project package contains the project data and imported audio, so do not put API keys inside it.

## Build

Open [Cadence.xcodeproj](Cadence.xcodeproj) in Xcode 27.3 or later, select the **Cadence** scheme, and run it for **My Mac**. The product is named **Cadence.app** and has bundle identifier `com.defendresolutions.cadence.native`. A command-line build from this directory is:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
zsh Scripts/fetch-stem-model.sh # fetches and SHA-256 verifies both 4- and 6-stem models
xcodebuild -project Cadence.xcodeproj -scheme Cadence -configuration Release \
  -derivedDataPath ./DerivedData -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= build
zsh Scripts/sign-local-build.sh "./DerivedData/Build/Products/Release/Cadence.app"
```

The last step is only for ad-hoc builds without a developer Team ID. It allows the host and its Audio Unit to load the locally signed frameworks, keeps the hardened runtime and removes the debugging entitlement. Use normal signing with your development team for a distributable app and omit this step.

The app target is a hardened standard macOS app and runs outside the App Sandbox so it can start the already-installed Codex CLI for the ChatGPT provider. The Audio Unit extension targets remain sandboxed. Do not distribute the app or a modified copy without following GPLv3, including its source-availability requirements.

## Tests

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
zsh Scripts/fetch-stem-model.sh # fetches and SHA-256 verifies both 4- and 6-stem models
xcodebuild -project Cadence.xcodeproj -scheme Cadence -configuration Debug \
  -destination 'platform=macOS,arch=arm64' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
  -only-testing:CadenceTests/CadenceProducerTests test
```

The test suite uses synthetic projects and mock provider responses. It does not send paid provider requests or use your private keys.
