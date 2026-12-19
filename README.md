# VoxMD

Hold a hotkey, talk freely, release. Speech is transcribed locally with Whisper, then an OpenAI-compatible LLM sorts
it into clean Markdown files: **To-dos**, **Project Ideas** and **Tech Notes**.

Targets macOS and Linux, written in Swift 6.

> **Status:** early development. You can already turn a WAV file into notes. Live recording with a hotkey is next; see
> the roadmap in [ARCHITECTURE.md](ARCHITECTURE.md).

## Build and test

Requires Swift 6.2 or newer (the dependency versions pinned in `Package.resolved` need the 6.2 toolchain).

```bash
swift build
swift test
```

That build can transcribe through a remote server. For local transcription with whisper.cpp (needs cmake):

```bash
Scripts/build-whisper.sh
swift build --traits Whisper
```

## Use

1. Create a config file and open it:

   ```bash
   swift run voxmd config init
   swift run voxmd config path
   ```

2. Choose how speech is transcribed:
   - **Locally:** download a ggml model from [ggerganov/whisper.cpp on Hugging Face](https://huggingface.co/ggerganov/whisper.cpp)
     (for example `ggml-large-v3-turbo-q5_0.bin`) and point `whisper.model_path` at it.
   - **Remotely:** set `whisper.backend = "remote"` and `whisper.remote_base_url` to a server with an OpenAI-compatible
     `/audio/transcriptions` endpoint. The recording is uploaded to that server.

3. Point `[llm]` at any OpenAI-compatible server. The default is Ollama on `localhost`. If the server needs a key, export
   it in the variable named by `llm.api_key_env` (`VOXMD_API_KEY` by default).

4. Turn a recording into notes:

   ```bash
   swift run --traits Whisper voxmd transcribe memo.wav
   ```

   Notes are appended to `todos.md`, `project-ideas.md` and `tech-notes.md` in `~/Documents/VoxMD`. If a step fails
   (for example the LLM is not running), the recording is kept and `voxmd retry` finishes it later.

   If the notes folder is synced between machines (iCloud, Dropbox), give each machine its own name:

   ```toml
   [output]
   machine_name = "macbook"   # a different one on every machine
   ```

   Notes then go to `todos.macbook.md`, `project-ideas.macbook.md` and so on, so two machines never edit the same
   file and the sync service has nothing to conflict on. Each machine also only finishes its own recordings;
   `voxmd retry` lists unfinished recordings from the others, and if a machine is gone, take over with
   `voxmd retry --adopt <id>`.

   Notes written before you set a name stay in `todos.md`. To continue in one file per machine, run
   `voxmd adopt-notes` on one machine; it renames `todos.md` to `todos.macbook.md` and so on without changing
   the content. If the sync service ever keeps two versions of a file (`todos 2.md`, "conflicted copy"), voxmd
   warns you and does not write their notes again; merge the files by hand.

## Layout

| Target | Purpose |
|---|---|
| `VoxMDCore` | Domain models, ports (protocols), `Pipeline`, `Coordinator` |
| `VoxMDStore` | `MarkdownStore` (output files) and `FileJournal` (crash-safe recordings) |
| `VoxMDConfig` | TOML configuration, validation, platform paths |
| `VoxMDWhisper` | Speech to text: whisper.cpp or a remote server |
| `VoxMDLLM` | Note extraction with an OpenAI-compatible LLM |
| `VoxMDHTTP` | HTTP transport shared by the two clients |
| `voxmd` | Command-line entry point |
