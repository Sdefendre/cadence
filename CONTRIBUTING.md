# Contributing to Cadence

Cadence is a native macOS application. Contributions should be focused, tested, and easy to review.

## Development setup

Use macOS on Apple silicon with Xcode 27.3 or later. Open `macOS/Cadence.xcodeproj`, select the **Cadence** scheme, and run on **My Mac**. Follow the build steps in [macOS/README.md](macOS/README.md) when the stem model is required.

Do not add API keys, model files, recordings, rendered audio, build products, or derived data to Git.

## Changes

1. Create a focused branch.
2. Keep product behavior, accessibility labels, and keyboard commands in sync with the interface.
3. Add or update tests for changed behavior when practical.
4. Update documentation when a user-visible workflow, model provider, file format, or privacy behavior changes.
5. Describe the behavior you tested in the pull request.

Preserve project compatibility where possible. Do not rename serialized project keys or alter document formats without a migration plan and tests.

## Tests

Run **make test** for the core, audio engine and app suites, **make ui** for interactive Mac tests, and **make screenshots** to capture demo scenes. The interface tests require an unlocked desktop and Xcode automation access. Close or save any active Cadence sessions first.

The Qwen suite starts a local HTTP server on an ephemeral loopback port. It checks model discovery, the outgoing request, privacy aliases and error handling without starting a model. The MP3 import tests use the original quarter-second synthetic test tone from the decoder suite in commit `83cdd52`. Only the test bundle includes it.

Use mock responses for provider tests. Do not use a paid API request as routine test coverage.

## Pull requests

Explain the user-facing result, the implementation boundary, tests run, and any known limits. Include screenshots or a short recording for visual changes. Do not include credentials, user recordings, private paths, or generated model assets.
