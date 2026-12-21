# VoxMD

Hold a hotkey, talk freely, release. Speech is transcribed locally with Whisper, then an OpenAI-compatible LLM sorts
it into clean Markdown files: **To-dos**, **Project Ideas** and **Tech Notes**.

Targets macOS and Linux, written in Swift 6.

> **Status:** early development. On macOS and Linux you can hold a hotkey, talk and get notes, and turn a WAV file into
> notes. See the roadmap in [ARCHITECTURE.md](ARCHITECTURE.md).
>
> **Linux live recording is not hand-tested yet.** It is covered by automated tests, a virtual keyboard and a systemd
> run on a VM, but nobody has used it with a physical keyboard, a microphone and a desktop. Expect rough edges and
> please report them.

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

## Install

Build an optimized binary and put it on your `PATH`. These commands include local transcription, so run
`Scripts/build-whisper.sh` first; leave out `--traits Whisper` if you only use a remote server.

```bash
swift build -c release --traits Whisper
mkdir -p ~/.local/bin
install .build/release/voxmd ~/.local/bin/voxmd
```

If your shell does not find `voxmd`, add `~/.local/bin` to `PATH`. On Linux the program uses the Swift runtime of the
toolchain that built it, so keep that toolchain installed. After updating, repeat these commands, and run
`voxmd service install` again if you use the login service.

## Use

1. Create a config file and open it:

   ```bash
   voxmd config init
   voxmd config path
   ```

2. Choose how speech is transcribed:
   - **Locally:** download a ggml model from [ggerganov/whisper.cpp on Hugging Face](https://huggingface.co/ggerganov/whisper.cpp)
     (for example `ggml-large-v3-turbo-q5_0.bin`) and point `whisper.model_path` at it.
   - **Remotely:** set `whisper.backend = "remote"` and `whisper.remote_base_url` to a server with an OpenAI-compatible
     `/audio/transcriptions` endpoint. The recording is uploaded to that server.

3. Point `[llm]` at any OpenAI-compatible server. The default is Ollama on `localhost`. If the server needs a key, export
   it in the variable named by `llm.api_key_env` (`VOXMD_API_KEY` by default), or keep it in the Keychain (macOS) or the
   Secret Service (Linux, needs `secret-tool` from libsecret) so that no service setup is needed:

   ```bash
   voxmd secret set llm        # asks for the key without showing it
   ```

   and set `llm.api_key_secret = "llm"` in the config. The environment variable wins when both exist.

4. Check the setup, then start listening:

   ```bash
   voxmd doctor
   voxmd run
   ```

   Hold **Right Option** (`hotkey.key`), talk, release. macOS asks for **Input Monitoring** and **Microphone**
   permission for the app you start voxmd from (for example Terminal). A microphone icon appears in the menu bar
   (red while recording; `feedback.menu_bar = false` hides it); its menu can start and stop a recording. To have it running from login on, use
   `voxmd service install`; macOS then asks for the permissions for the `voxmd` program itself (add it in System Settings if it does not), and a hosted LLM's key must
   be given to launchd with `launchctl setenv VOXMD_API_KEY <key>` because a login item does not see your shell (a key stored with `voxmd secret set` needs none of this).
   `voxmd service uninstall` removes it.

   **Linux** (not hand-tested on a real desktop yet): the default hotkey is **Right Alt** (`KEY_RIGHTALT`; `hotkey.key` also takes `KEY_F13` and the like, or
   the macOS names such as `right_option`). voxmd reads the key from `/dev/input`, which works on X11 and Wayland alike
   but needs your user in the `input` group:

   ```bash
   sudo usermod -aG input $USER    # then log out and in again
   ```

   **Or let the desktop watch the shortcut** (GNOME 48 and later, KDE Plasma, Hyprland; no `input` group needed; not
   yet tried on a real desktop):

   ```toml
   [hotkey]
   backend = "portal"
   portal_trigger = "CTRL+ALT+space"   # only a suggestion; the desktop has the last word
   ```

   The first start may open a dialog that asks you to confirm the keys, and you change them later in the desktop's
   keyboard settings. A modifier on its own (such as Right Alt) cannot be used this way. voxmd writes a hidden
   `.desktop` file to `~/.local/share/applications`, without which the desktop refuses the shortcut. `voxmd doctor`
   says whether your desktop offers this. After switching an installed service to the portal, run
   `voxmd service install` again.

   `voxmd service install` writes a `systemd --user` unit and starts it. Put a hosted LLM's key in
   `~/.config/voxmd/environment` (`VOXMD_API_KEY=...`, mode 600), because a service does not see your shell (or store it with `voxmd secret set`); look at
   the log with `journalctl --user -u voxmd -f`. Notifications need `notify-send` (libnotify) and sounds
   `canberra-gtk-play` (libcanberra); without them voxmd stays silent.

   **No access to `/dev/input`** (or you prefer your desktop's own shortcuts)? The daemon still runs and listens on a
   Unix socket, so bind these in your window manager, for example in Sway or Hyprland:

   ```bash
   voxmd record start     # on key press
   voxmd record stop      # on key release
   voxmd record toggle    # where only one event can be bound
   ```

5. Or turn an existing recording into notes:

   ```bash
   voxmd transcribe memo.wav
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
| `VoxMDAudio` | Microphone capture with miniaudio (`CMiniaudio` is its C shim) |
| `VoxMDPlatform` | Global hotkey (CGEventTap, evdev, desktop portal), control socket, permission checks, sounds and notifications, LaunchAgent and systemd unit |
| `CInputShim` | The evdev `ioctl`s Swift cannot call (Linux only) |
| `VoxMDDBus` | Small D-Bus client used by the desktop portal hotkey |
| `VoxMDWhisper` | Speech to text: whisper.cpp or a remote server |
| `VoxMDLLM` | Note extraction with an OpenAI-compatible LLM |
| `VoxMDHTTP` | HTTP transport shared by the two clients |
| `voxmd` | Command-line entry point |
