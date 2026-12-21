# CLAUDE.md

Guidance for Claude agents working in this repository.

## What this project is

VoxMD: hold a hotkey, talk, release. Speech is transcribed locally with Whisper, an OpenAI-compatible LLM splits the
transcript into to-dos, project ideas and tech notes, and the result is appended to plain Markdown files.
Swift 6, macOS and Linux.

`ARCHITECTURE.md` holds the design, the reasons behind each library choice and the phased roadmap. Read it before
starting a new phase or changing a module boundary, and update it in the same piece of work when the code diverges.

## Commands

```bash
swift build
swift test
swift test --filter PipelineTests        # one suite
swift run voxmd --help
```

Swift 6.2+ is required (dependency versions pinned in `Package.resolved` need it).

Local transcription is behind the `Whisper` package trait. A plain build needs neither cmake nor the submodule; to
build or test the whisper.cpp integration:

```bash
Scripts/build-whisper.sh          # once; needs cmake
swift test --traits Whisper
```

Changes to `VoxMDWhisper`, `CWhisper` or the linker settings must be tested both with and without the trait.

Linux is a first-class target and macOS-only success proves nothing about it (Foundation, Glibc and the linker all
differ). If Docker is available, verify in a container before calling work done:

```bash
docker run --rm -v "$PWD":/src:ro swift:6.2 bash -c 'mkdir /work && cd /src && tar --exclude=.build --exclude=.git -cf - . | tar -xf - -C /work && cd /work && swift test'
```

## Code map

- `Sources/VoxMDCore` — models, ports (protocols), `Pipeline`, `Coordinator`. Pure Swift.
- `Sources/VoxMDStore` — `MarkdownStore` (output files) and `FileJournal` (crash-safe recordings).
- `Sources/VoxMDConfig` — TOML config model, defaults, validation, platform paths.
- `Sources/VoxMDHTTP` — HTTP transport protocol and its AsyncHTTPClient implementation. Fake it in tests.
- `Sources/VoxMDLLM` — `Organizer` for OpenAI-compatible chat completions: prompt, output-mode fallback, reply parsing.
- `Sources/CInputShim` — the evdev `ioctl`s Swift cannot call (Linux; empty C elsewhere).
- `Sources/VoxMDDBus` — D-Bus wire format and client, without libdbus; `Tests/DBusTestSupport` is a fake bus.
- `Sources/VoxMDPlatform` — hotkey (CGEventTap / evdev / desktop portal), control socket, notifier, secret store, LaunchAgent / systemd unit.
- `Sources/VoxMDWhisper` — `Transcriber` implementations: in-process whisper.cpp (`CWhisper`) and a remote server.
- `Vendor/whisper.cpp` — pinned submodule. Do not edit; `Vendor/build/` is generated.
- `Sources/voxmd` — CLI entry point and the only place where concrete implementations are wired together.
- `Tests/<Target>Tests` — swift-testing (`import Testing`), not XCTest.

## Invariants

These are the properties the design exists to guarantee. Keep them true and keep them tested.

1. **Nothing the user said is lost.** Audio is journaled before any processing. Each stage
   (`recorded → transcribed → organized → done`) is persisted before the next starts, and a failure leaves the entry
   retryable from the stage it reached.
2. **Retries never duplicate notes.** `NoteStore.append` is idempotent per `(transcript id, item index)` through the
   hidden `vx:` marker.
3. **User content is append-only.** Never rewrite or reformat text already in the output Markdown files.
4. **A bad LLM response is a failure, not an empty result.** Only an explicit `"items": []` means "nothing to store";
   anything unparsable must throw so the entry stays pending.
5. **`VoxMDCore` knows no C library, network client or platform API.** The outside world sits behind a protocol.
6. **Secrets never live in the config file.** They come from environment variables named in the config, or from the
   system secret store (Keychain / Secret Service) under a name the config holds. Never store, log, print or commit API
   keys, and never pass one in a command's argument list.

## Conventions

- Everything committed is in English: code, comments, docs, commit messages.
- Keep developer-machine details out of committed files: no absolute local paths, usernames or local tool setups.
- Swift 6 language mode with strict concurrency. Prefer actors and `Sendable` values; justify any `@unchecked Sendable`.
- Unit tests do not touch the network, a real model, a microphone or the user's home directory. Inject fakes and use
  temporary directories.
- The category enum is `NoteCategory`: the name `Category` is ambiguous with an Objective-C type on Apple platforms.
- A new config key needs a default, validation where applicable, and a line in `ConfigLoader.exampleTOML` (a test
  checks that the example parses back to the defaults).

## Git

- Commit after each logical change, one concern per commit, building and passing tests.
- Conventional Commits (`feat(scope):`, `fix:`, `docs:`, `test:`, `ci:`, `chore:`), imperative subject, and a short
  body saying what changed and why.
- Do not push unless the user asks for it.
