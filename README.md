# VoxMD

Hold a hotkey, talk freely, release. Speech is transcribed locally with Whisper, then an OpenAI-compatible LLM sorts
it into clean Markdown files: **To-dos**, **Project Ideas** and **Tech Notes**.

Targets macOS and Linux, written in Swift 6.

> **Status:** early development. The domain pipeline, Markdown store, journal and configuration are in place and
> tested; audio capture, Whisper, the LLM client and the hotkey layers are planned. See [ARCHITECTURE.md](ARCHITECTURE.md)
> for the design, library choices and roadmap.

## Build and test

```bash
swift build
swift test
```

Requires Swift 6.2 or newer (the dependency versions pinned in `Package.resolved` need the 6.2 toolchain).

## Try the CLI

```bash
swift run voxmd config init     # write a commented example config
swift run voxmd config check    # validate it
swift run voxmd config path     # show where the config file lives
```

## Layout

| Target | Purpose |
|---|---|
| `VoxMDCore` | Domain models, ports (protocols), `Pipeline`, `Coordinator` |
| `VoxMDStore` | `MarkdownStore` (output files) and `FileJournal` (crash-safe recordings) |
| `VoxMDConfig` | TOML configuration, validation, platform paths |
| `voxmd` | Command-line entry point |
