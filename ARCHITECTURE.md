# VoxMD — Architecture and Library Choices

> Hold a single hotkey, talk freely, release. The speech is transcribed locally with Whisper, then a small LLM
> sorts it into clean Markdown files under **To-dos / Project Ideas / Tech Notes**.

Target platforms: **macOS (Apple Silicon first)** and **Linux (x86_64 / arm64)**. Language: **Swift 6**.

---

## 1. Decision summary

| Area | Choice | Rationale / notes |
|---|---|---|
| Language / concurrency | Swift 6, structured concurrency (`actor`, `AsyncStream`) | The hotkey → record → STT → LLM → file chain is naturally asynchronous |
| Packaging | SwiftPM (single package, multiple targets) | Same build on both platforms |
| STT | **whisper.cpp** (C API called directly from Swift) | Runs on Linux and macOS: Metal/Accelerate on Mac, CPU/Vulkan/CUDA on Linux. WhisperKit is Apple-only, so it was ruled out |
| Audio capture | **miniaudio** (single-header C target) | One API over CoreAudio / PulseAudio / ALSA / PipeWire; can open the device directly as 16 kHz mono f32 |
| Global hotkey (hold-to-talk) | Platform-specific: `CGEventTap` on macOS, `evdev` on Linux (+ optional portal) | Hold-to-talk needs separate **press and release** events, which most off-the-shelf libraries do not provide |
| LLM | Any OpenAI-compatible `/v1/chat/completions`, via a **thin in-house client** | Ollama, LM Studio, llama.cpp server, OpenRouter and OpenAI share this interface; only chat + structured output are needed |
| HTTP | **AsyncHTTPClient** (swift-nio) | `URLSession` on Linux (FoundationNetworking, libcurl) has a history of problems; this gives identical behaviour on both platforms |
| CLI | **swift-argument-parser** | Standard choice |
| Configuration | **TOML** (TOMLKit) | Human-friendly, supports comments |
| Logging | **swift-log** | Swappable backends (stderr, journald / os_log) |
| Testing | **swift-testing** | Ships with Swift 6 |
| Output | Plain Markdown + `flock` + atomic writes | Compatible with Obsidian and any editor |

Deliberately **not used**:

- `WhisperKit` — no documented Linux support.
- `SwiftWhisper` — last push 2024-05; vendors an old whisper.cpp.
- `MacPaw/OpenAI` — too heavy for a single endpoint.
- `KeyboardShortcuts` — modifier+key combinations only, centred on a recorder UI, no Linux.
- `AudioKit` — Apple-only.

---

## 2. High-level flow

```
 ┌───────────────┐  press/release   ┌──────────────┐
 │ HotkeyMonitor │ ───────────────▶ │  Coordinator │  (actor, state machine)
 │ (mac / linux) │                  └──────┬───────┘
 └───────────────┘                         │ start / stop
                                           ▼
                                  ┌────────────────┐   PCM f32, 16 kHz, mono
                                  │ AudioRecorder  │ ───────────────┐
                                  │ (miniaudio)    │                │
                                  └────────────────┘                ▼
                                                           ┌────────────────┐
                                                           │  Journal       │  raw audio + transcript persisted
                                                           │  (inbox/*.json)│  (nothing is ever lost)
                                                           └────────┬───────┘
                                                                    ▼
                                  ┌────────────────┐        ┌────────────────┐
                                  │  Transcriber   │◀───────│   Pipeline     │
                                  │  (whisper.cpp) │        │   (actor)      │
                                  └────────────────┘        └────────┬───────┘
                                                                     ▼
                                  ┌────────────────┐        ┌────────────────┐
                                  │  Organizer     │◀───────│                │
                                  │  (LLM client)  │        │                │
                                  └────────────────┘        └────────┬───────┘
                                                                     ▼
                                                           ┌────────────────┐
                                                           │ MarkdownStore  │ → todos.md
                                                           │ (flock+atomic) │   project-ideas.md
                                                           └────────────────┘   tech-notes.md
                                  Notifier (sound/notification) ◀── Coordinator events
```

**Durability principle:** write first, process later. As soon as a recording ends, the audio (WAV) and transcript are
written under `inbox/`. If the LLM is unreachable or returns garbage, the entry stays `pending` and is retried by
`voxmd retry` or on the next start. Nothing the user says is silently lost.

---

## 3. SwiftPM targets

```
voxmd/
├── Package.swift
├── ARCHITECTURE.md
├── Vendor/
│   ├── whisper.cpp/            # git submodule, pinned tag (e.g. v1.9.6)
│   └── miniaudio/              # miniaudio.h
├── Scripts/
│   └── build-whisper.sh        # builds static libwhisper/libggml with CMake (mac + linux)
├── Sources/
│   ├── CWhisper/               # systemLibrary / modulemap: exposes whisper.h to Swift
│   ├── CMiniaudio/             # miniaudio.h + thin C shim (callback → ring buffer)
│   ├── CInputShim/             # (Linux only) C shim for <linux/input.h> macros / ioctls
│   ├── VoxMDDBus/              # small D-Bus client (pure Swift), for the desktop portal
│   ├── VoxMDHTTP/              # HTTP transport protocol + AsyncHTTPClient implementation
│   ├── VoxMDCore/              # pure Swift: models, protocols, Pipeline, Coordinator, journal port
│   ├── VoxMDConfig/            # TOML config model, validation, platform paths (depends on TOMLKit only)
│   ├── VoxMDAudio/             # MiniaudioRecorder, WAV writer
│   ├── VoxMDWhisper/           # WhisperTranscriber (+ RemoteTranscriber)
│   ├── VoxMDLLM/               # OpenAICompatibleOrganizer, schema, response hardening
│   ├── VoxMDStore/             # MarkdownStore, Journal, file locking
│   ├── VoxMDPlatform/          # HotkeyMonitor/Notifier protocols + #if os() factory
│   │   ├── macOS/              # CGEventTap, UNUserNotification, permission checks
│   │   └── Linux/              # evdev, notify-send, desktop portal
│   └── voxmd/                  # executable: argument-parser commands + daemon
└── Tests/
```

Dependency direction: `voxmd → {Config, Platform, Audio, Whisper, LLM, Store} → Core`. `Core` knows no C library and no
platform API; the whole outside world sits behind protocols, so Pipeline tests run against fake components.

**Status:** everything needed to process an audio file exists (phases 0 and 1), and so does live recording on macOS
(phase 2) and Linux (phase 3): `CMiniaudio`, `VoxMDAudio`, `CInputShim` and `VoxMDPlatform`, which holds the macOS half
(`MacHotkeyMonitor`, `MacNotifier`, `LaunchAgent`), the Linux half (`EvdevHotkeyMonitor`, `PortalHotkeyMonitor` over
`VoxMDDBus`, `LinuxNotifier`, `SystemdUnit`) and what both share (`ControlSocket`, `FeedbackPlan`).

### Core protocols (`VoxMDCore`)

```swift
public enum HotkeyEvent: Sendable { case pressed, released }

public protocol HotkeyMonitor: Sendable {
    /// Emits key-down / key-up events as a stream.
    func events() -> AsyncStream<HotkeyEvent>
}

public protocol AudioRecorder: Sendable {
    func start() async throws
    /// 16 kHz, mono, Float32 samples
    func stop() async throws -> AudioClip
}

public protocol Transcriber: Sendable {
    /// Returns plain text; the pipeline stamps it with the journal entry ID to make a `Transcript`.
    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> RawTranscription
}

public protocol Organizer: Sendable {
    func organize(_ transcript: Transcript) async throws -> [NoteItem]
}

public enum NoteCategory: String, Codable, Sendable, CaseIterable { case todo, idea, techNote = "tech_note" }

public struct NoteItem: Codable, Sendable {
    public var category: NoteCategory
    public var title: String          // short heading
    public var body: String           // cleaned-up content
    public var tags: [String]
    public var project: String?       // set when an idea/note belongs to a project
    public var due: String?           // raw phrase if a date was mentioned ("tomorrow", "by Friday")
}

public protocol NoteStore: Sendable {
    /// Must be idempotent per `(source.id, index)`: a retry never duplicates notes.
    func append(_ items: [NoteItem], source: Transcript) async throws
}

public protocol Journal: Sendable {
    func begin(id: String, clip: AudioClip, createdAt: Date) async throws -> JournalEntry
    func save(_ entry: JournalEntry) async throws
    func audio(for entry: JournalEntry) async throws -> AudioClip
    func pending() async throws -> [JournalEntry]       // not yet `done`, oldest first
    func claim(id: String) async throws -> JournalClaim // .claimed(entry) | .busy | .notPending
    func release(id: String) async
}
```

`NoteCategory` is not called `Category` because that name is ambiguous with an Objective-C runtime type on Apple
platforms. A journal entry moves through the stages `recorded → transcribed → organized → done`; each stage is saved
before the next starts, and `Pipeline.retryPending()` resumes an entry from the stage it reached.

An entry is only processed while it is **claimed**, so the daemon and a `voxmd retry` in another process never work on
the same recording at once. `begin` returns the entry already claimed (before it is visible to `pending()`);
`retryPending()` claims each listed entry without waiting, skips the ones that are busy and resumes from the state read
after the claim was taken, not from the listing. `FileJournal` implements a claim as a `flock` on `inbox/<id>.lock`:
the kernel releases it if the process dies, so there are no stale claims to expire. The lock file is deleted only after
the entry is `done`.

A `flock` does not cross machines, and the notes folder may be synced by iCloud or Dropbox, which offer nothing atomic
to build a distributed lock on. Each machine therefore journals into `inbox/<machine-id>/` and only processes what is
in there (`SharedInbox`). The ID is a hash of the OS machine identifier. Unfinished entries of other machines, and
entries directly in `inbox/` from before it was split, are listed by `voxmd retry` and only processed after an explicit
`voxmd retry --adopt <id>`, since only the user knows that the other machine is not coming back.

---

## 4. Component details

### 4.1 Global hotkey (the riskiest part)

Requirement: **hold a single key** (e.g. Right Option / F13 / Caps Lock). Press and release must be separate events.

**macOS — `CGEventTap`** (ApplicationServices, no third-party dependency)
- Modifier-only keys are observed through `flagsChanged`, regular keys through `keyDown` / `keyUp`. Auto-repeated
  `keyDown` events are ignored. The left and right twin of a modifier are told apart by the device-specific bit of
  the event flags (`right_option` is bit `0x40`). Names: `left|right_` + `shift|control|option|command`, `fn`,
  `f1`–`f20`, `keycode:<n>`. Caps Lock is not offered: it reports a toggle, not press and release.
- The tap is `listenOnly`: it never alters or swallows keystrokes and needs only Input Monitoring. When macOS
  disables a tap (a slow callback) it is re-enabled and the key counts as released.
- Permissions: **Input Monitoring** and **Microphone**. First launch guides the user; `voxmd doctor` checks them.
- The tap runs on its own thread with a `CFRunLoop`; events are bridged into an `AsyncStream`.
- Fallback that needs no permission: Carbon `RegisterEventHotKey` reports press and release but cannot bind a
  modifier-only key.

**Linux — three layers**
1. **evdev (default):** read `/dev/input/event*` (`struct input_event`; `EV_KEY` value 1 = press, 0 = release,
   2 = repeat). Works independently of X11/Wayland; the only requirement is that the user belongs to the `input`
   group. Because `ioctl` macros cannot be imported into Swift, a small `CInputShim` C target is needed (its code is
   empty on other platforms). A device counts as a keyboard for this purpose when `EVIOCGBIT` says it offers the
   configured key, and inotify on `/dev/input` handles hot-plug (`IN_CREATE` for the node, `IN_ATTRIB` for the moment
   udev makes it readable). One reading thread polls every device plus a wake pipe; the key counts as held while any
   device holds it, and a device that vanishes while holding it counts as a release. The devices are only read, never
   grabbed, so the key still reaches the desktop. `hotkey.key` takes `KEY_*` names (modifiers, `KEY_F1`–`KEY_F24`, a
   few more), `keycode:<n>` for a raw code, and the macOS spellings (`right_option` is `KEY_RIGHTALT`, `right_command`
   is `KEY_RIGHTMETA`), so one config serves both systems. `EvdevKey` is pure Swift and tested everywhere.
   Without read access (or without a keyboard) `voxmd run` does not give up: it says why and keeps serving the
   socket below, so a desktop shortcut can still drive it.
2. **XDG GlobalShortcuts portal (optional, `hotkey.backend = "portal"`):** the desktop owns the key and its
   `Activated` / `Deactivated` signals map onto hold-to-talk, with no group membership. It exists only in the GNOME,
   KDE Plasma and Hyprland portal backends (not Sway or most wlroots compositors), and KDE has bug reports of
   `Deactivated` firing when an unrelated key is released — so it is not the default.
   - **D-Bus:** `VoxMDDBus` speaks the wire protocol itself (marshalling, `EXTERNAL` authentication, calls, signals,
     path and abstract sockets). libdbus or sd-bus would add a system package and a second C shim to the Linux build
     for a handful of calls.
   - **Identity:** xdg-desktop-portal 1.21 refuses global shortcuts to an application it cannot name, and it cannot
     name a daemon that was not started by the desktop. voxmd therefore calls `host.portal.Registry.Register` (1.19.4
     and later) before anything else, with the app id `io.github.ardadev_command.voxmd`, and writes the matching
     hidden `.desktop` file that the portal looks up.
   - **Session:** `CreateSession`, then `BindShortcuts` with the one shortcut `push-to-talk`. The desktop may ask the
     user to confirm, so that answer is awaited on the reading thread. `preferred_trigger` is `hotkey.portal_trigger`,
     or `hotkey.key` when it is a function key; a modifier on its own, such as the default Right Alt, cannot be
     written in the portal's shortcut syntax, so the user picks the keys in the desktop.
   - **Robustness:** only signals sent by the owner of the portal's bus name count. A closed session, a stopped portal
     or a lost bus releases a held key. A restarted portal gets a new session. The event stream never ends for any of
     these, because the daemon exits when it does.
   - **Service:** with this backend the systemd unit is ordered after, and wanted by, `graphical-session.target`,
     because the portal is not there before the desktop session.
3. **Compositor bindings:** `voxmd record start` / `stop` / `toggle` / `status` forward the command to the daemon
   over a Unix socket. Users can bind these to their window manager's shortcuts (e.g. `bindsym` in Sway or `bind` in
   Hyprland; if press and release can be bound separately it behaves as hold-to-talk, otherwise as toggle). The
   socket (macOS has it too) is `$XDG_RUNTIME_DIR/voxmd.sock`, else `<tmp>/voxmd-<uid>.sock`, or `control.socket_path`.
   It is created with mode 0600, so only the user's own processes can connect, and the protocol is one command word in,
   one `ok …` / `error …` line out. A second daemon is refused while the first answers; the leftover file of a dead one
   is replaced; a file that is not a socket is never touched. A stop that comes over the socket never discards a short
   recording (the user asked for exactly that one), unlike a key release shorter than `min_hold_ms`.

Shared behaviour (Coordinator state machine): `idle → recording → idle`. Presses shorter than 300 ms are treated as
accidental and discarded; recordings are cut automatically at an upper limit (default 120 s). Finished clips go to a
serial worker, so a new recording can start while earlier ones are still being processed; they are handled in order.

### 4.2 Audio capture — miniaudio
- A single `miniaudio.h` (v0.11.24, MIT-0, vendored in `Sources/CMiniaudio`), compiled in the `CMiniaudio` C target;
  the backend is chosen automatically (macOS: CoreAudio; Linux: PulseAudio / PipeWire-pulse / ALSA).
- The device is opened directly as **16 kHz, mono, f32** (miniaudio resamples), so no extra conversion is needed for
  Whisper.
- No Swift is called inside the audio callback. It only copies samples into a buffer allocated for the longest
  allowed recording (`max_record_seconds` + 5 s, 120 s ≈ 7.7 MB). Because the device is closed before the buffer is
  read, no ring buffer or lock is needed; audio past the end of the buffer is dropped. `audio.device` selects an
  input by name (case-insensitive); `voxmd doctor` lists them.
- A 150–250 ms **pre-roll** could be achieved by keeping the device warm; the first version opens and closes the
  device on every press (simple, and the OS microphone indicator stays honest).

### 4.3 STT — whisper.cpp
- **Integration:** the root of whisper.cpp v1.9.6 (2026-11-23) no longer contains a `Package.swift`; the official
  routes are CMake and, for Apple platforms, an XCFramework. Therefore:
  - `Scripts/build-whisper.sh` builds whisper.cpp **statically** with CMake (macOS: Metal + Accelerate; Linux: CPU,
    optionally `-DGGML_VULKAN=1` / `-DGGML_CUDA=1`),
  - `CWhisper` is a `systemLibrary` target (modulemap + `whisper.h`), and `VoxMDWhisper` links that output,
  - both are gated behind the `Whisper` package trait: `swift build` works without cmake or the submodule, and
    `swift build --traits Whisper` produces a binary with local transcription.
  - Alternative: on macOS use the release XCFramework as a `binaryTarget`. Linux still needs CMake, so a single path
    (CMake) is preferred over two.
- **Calls:** `whisper_init_from_file_with_params` runs once and the context is **kept warm** for the daemon's lifetime
  (loading a model on every recording would take seconds). `whisper_full` is blocking, so it is wrapped behind an
  `async` interface on a dedicated thread/queue; only one inference runs at a time.
- **Model:** the recommended default is `ggml-large-v3-turbo-q5_0` (roughly 0.6 GB) for multilingual accuracy; use
  `small` or `base` on constrained machines. Selectable in config and downloadable with `voxmd models pull <name>`.
- **Language:** configurable (`language = "auto"` or an explicit code such as `"en"`, `"tr"`). Pinning the language is
  more reliable than auto-detection on short clips. `initial_prompt` accepts a vocabulary hint (project names,
  jargon) to improve recognition of technical terms.
- **VAD:** whisper.cpp's Silero VAD support trims silences in rambling speech — and the text Whisper tends to
  hallucinate over silence. It needs a separate model and is enabled by setting `whisper.vad_model_path`; `voxmd doctor`
  warns when `vad` is on without a model. `vad_threshold`, `vad_min_speech_ms`, `vad_min_silence_ms` and
  `vad_speech_pad_ms` pass whisper.cpp's own parameters through, with its defaults; they have not been tuned against
  real speech yet.
- **Silence gate:** a recording whose loudest sample is below `audio.silence_threshold_db` (default -60 dBFS) is
  journaled like any other but not transcribed, and ends as an empty entry. The VAD model is only one way to avoid
  invented text, and it does not apply to the remote backend or to a blocked microphone, which delivers digital
  silence. The check sits in `Pipeline`, after the journal write, so the audio is still kept for `keep_audio_days`.
- **Fallback implementation:** `RemoteTranscriber` implements the same protocol over
  `POST /v1/audio/transcriptions` (whisper-server / faster-whisper-server / any OpenAI-compatible server). If the C
  integration is delayed, the MVP can run on this.

### 4.4 LLM organizer — OpenAI-compatible client
- Only `POST {base_url}/chat/completions` (plus optional `GET /models` for `doctor`). Settings: `base_url`, `model`,
  `api_key_env`, `timeout`, `temperature = 0.2`.
- **Structured-output ladder** (servers differ in support):
  1. try `response_format: {type: "json_schema", ...}`,
  2. if rejected, `json_object`,
  3. otherwise prompt-only plus tolerant parsing (strip code fences / leading prose).
  The step that worked is cached per `base_url`.
- **Schema:** `{ "items": [NoteItem, ...] }`. One utterance can be split into several items ("buy milk, and also I
  have an app idea…").
- **System-prompt principles:** remove filler words and repetition; do not change meaning or language (keep the
  speaker's language and technical terms as spoken); when unsure, choose `tech_note`; never invent content; return
  `items: []` for empty or meaningless transcripts.
- **Privacy:** if `base_url` is local (Ollama / LM Studio / llama.cpp), no data leaves the machine; if it is remote,
  only **text** is sent — never audio. `doctor` states this explicitly.
- The API key is never stored in the config. It is read from the environment variable named by `api_key_env`, and
  when that is unset from a **secret store**: the login Keychain on macOS (Security framework, `service = voxmd`,
  `account = <name>`) or the Secret Service on Linux through `secret-tool` (attributes `service = voxmd`,
  `name = <name>`). The config only holds the secret's *name* (`llm.api_key_secret`,
  `whisper.remote_api_key_secret`); `voxmd secret set|delete|status <name>` manages the value, which is read from a
  hidden prompt or a pipe and travels to `secret-tool` through stdin, never through an argument list that `ps` shows.
  The store is only asked when a name is configured and the variable is empty, so nobody who does not opt in sees a
  Keychain prompt. A store that fails (locked keyring, no `secret-tool`) is a warning, not a reason to stop recording.
  macOS ties a keychain item to the program that created it, so a rebuilt, differently signed `voxmd` can be asked for
  permission once; a stored key also reaches the LaunchAgent without `launchctl setenv`.

### 4.5 Markdown store
Default root: `~/Documents/VoxMD/` (configurable).

```
VoxMD/
├── todos.md            # To-dos
├── project-ideas.md    # Project Ideas
├── tech-notes.md       # Tech Notes
└── .voxmd/             # journal, raw transcripts, WAVs (optional retention period)
    └── inbox/<machine-id>/
```

Format (new entries are appended under the current day's section):

```markdown
# To-dos

## 2026-12-15
- [ ] Pay the invoice (due: by Friday) #money  <!-- vx:01JF....0 19:52 -->
```

```markdown
# Project Ideas

## 2026-12-15

### Voice note tool

A CLI that sorts spoken thoughts into Markdown files.

**Project:** voxmd · #cli #swift

<!-- vx:01JF....1 19:52 -->
```

- Each entry ends with a hidden comment carrying an **identifier** (`<transcript ULID>.<item index>`) and the time →
  de-duplication, no double writes on `retry`, and room for tooling to update entries later.
- Writing: take `flock(LOCK_EX)` on the file → write to a temporary file → `rename` (atomic). The file stays intact
  even while the user has it open in Obsidian or another editor.
- Missing headings and day sections are created; existing content is **never rewritten**, only appended to. A heading
  is only added to files the store creates itself; a pre-existing file keeps its own structure.
- Headings and file names are configurable, so the output language is not tied to English.
- **Synced folders:** a sync service cannot merge a file that changed on two machines, and a writer cannot prevent
  that, so every file needs a single writer. With `output.machine_name = "macbook"` this machine writes
  `todos.macbook.md`, `project-ideas.macbook.md` and so on, and another machine its own set. Idempotency still holds
  across all of them: an entry is recognised by its `vx:` marker in the shared file and in every machine's file. The
  name is claimed in `.voxmd/claims/<name>/<machine-id>.json`, one file per machine so that the claim itself is never
  a file two machines write. The claims are checked on every write: when two machines claimed the same name before the
  sync service delivered either claim, the earliest claim (then the machine ID) wins on both sides and the other machine
  is refused from then on, its recordings staying pending. Left empty (the default), one shared set of files is used.
  Copies the sync service makes of an output file it could not merge (`todos 2.md`, `… (conflicted copy).md`,
  `….sync-conflict-….md`) are recognised: their entries count as written, and the CLI warns that they need merging.
  Notes from before the name was set stay in `todos.md` until `voxmd adopt-notes` renames the shared files to this
  machine's names (content untouched, so the append-only rule holds; a file whose new name exists is left alone).

### 4.6 Daemon, CLI and UX
Commands (`swift-argument-parser`):

| Command | Purpose |
|---|---|
| `voxmd run` | Daemon (foreground); listens for the hotkey and the control socket, retries earlier recordings on start |
| `voxmd record start\|stop\|toggle\|status` | External trigger over a socket |
| `voxmd doctor` | Check config, hotkey, permissions, input devices, model file, LLM reachability, notes folder |
| `voxmd service install\|uninstall\|status` | Manage the macOS LaunchAgent or the Linux `systemd --user` unit |
| `voxmd models pull\|list` | Manage Whisper models |
| `voxmd retry [--list] [<id>…] [--adopt <id>]` | Reprocess this machine's pending recordings (all, or only the named ones; `--list` shows what waits and why), optionally taking over one from another machine |
| `voxmd adopt-notes` | Rename the shared note files (`todos.md`) to this machine's `machine_name` files, once, on one machine |
| `voxmd secret set\|delete\|status <name>` | Keep an API key in the Keychain / Secret Service; the config refers to it by name |
| `voxmd config init\|path\|check` | Create, locate and validate the TOML config |
| `voxmd transcribe <wav>` | Run on a file (debugging / testing) |

- **Service:** a `LaunchAgent` plist on macOS (`com.voxmd.agent`, in `~/Library/LaunchAgents`), a `systemd --user` unit
  on Linux (`voxmd.service`, in `$XDG_CONFIG_HOME/systemd/user`). Both restart the daemon after a crash but not after a
  clean exit (`SIGINT` / `SIGTERM` finish the recording in progress and the queue, then exit 0), and hold no secrets: a
  launchd job does not see the shell's variables, so a hosted LLM's key is given with `launchctl setenv`; the systemd
  unit reads an optional `EnvironmentFile=-` next to the config (`environment`, `KEY=value` lines, mode 600). Neither
  is written by voxmd. The unit quotes every `ExecStart` word and doubles `%` and `$`, which systemd would otherwise
  expand, and sets `TimeoutStopSec=120` so a recording in progress can finish. macOS grants Input Monitoring and
  Microphone to the program, so the job asks for them for the `voxmd` binary itself. The signal handlers' dispatch
  sources must stay referenced for the whole run: an optimized build released them early and the daemon then ignored
  `SIGTERM`, which `systemctl stop` showed as a 2-minute timeout.
- **Feedback:** short sound cues for start/stop and a notification for the result, switched by `[feedback]`. A plain
  command-line binary has no bundle, so `UNUserNotificationCenter` is out of reach; macOS uses `afplay` and
  `osascript` (text passed as an argument, never as script source). Linux uses `notify-send` (after `--`, so a note
  starting with a dash is not read as an option) and `canberra-gtk-play` with freedesktop sound names, each looked up
  in `PATH` when needed and skipped when absent.
- **Menu-bar icon (macOS, `feedback.menu_bar`, on by default):** an `NSStatusItem` shows whether voxmd is idle, recording
  (red filled microphone) or filing notes (waveform), and its menu offers start/stop, the notes folder and quit (which
  ends the daemon like `SIGTERM`: the recording in progress and the queue are finished first). It is a view only:
  `Coordinator.activityUpdates()` publishes `(isRecording, queued)` and an `ObservingNotifier` passes the result of the
  last recording along; `MenuBarStatus` turns that into text and icon and is tested without a desktop. The core does
  not depend on it. Getting a click to open the menu cost an architectural detail: AppKit hands mouse events to
  `NSApplication.run()` on the main thread, and neither Swift's async `main` (a plain run loop, nothing fetches the
  events) nor `run()` started from inside a main-queue block (it starves the main queue, so signal handlers and
  `@MainActor` hops stop) works. `VoxMD.main()` is therefore synchronous: the command runs in a task while
  `ApplicationHost` keeps the main thread, running `NSApplication.run()` for `voxmd run` and `dispatchMain()` for
  everything else. The icon is created before that loop starts, and later updates go through the main queue instead
  of awaiting the main actor.

---

## 5. Configuration example

Location: `~/.config/voxmd/config.toml` on Linux, `~/Library/Application Support/voxmd/config.toml` on macOS.

```toml
[hotkey]
key = "right_option"        # linux: "KEY_RIGHTALT" / "KEY_F13"
min_hold_ms = 300
max_record_seconds = 120
backend = "evdev"           # linux: "portal" lets the desktop watch a global shortcut
portal_trigger = ""         # keys to suggest to the desktop, such as "CTRL+ALT+space"

[audio]
device = "default"
silence_threshold_db = -60  # quieter recordings are not transcribed; -120 only catches digital silence

[whisper]
backend = "local"           # "local" | "remote"
model_path = "~/.local/share/voxmd/models/ggml-large-v3-turbo-q5_0.bin"
language = "auto"           # or an explicit code: "en", "tr", ...
vad = true
vad_model_path = ""         # ggml Silero VAD model; VAD is off while empty
vad_threshold = 0.5         # speech probability needed, 0...1
vad_min_speech_ms = 250
vad_min_silence_ms = 100
vad_speech_pad_ms = 30
initial_prompt = "Swift, SwiftPM, Kubernetes, Whisper, Markdown"
remote_base_url = "http://localhost:8080/v1"   # used when backend = "remote"
remote_model = "whisper-1"
remote_api_key_env = "VOXMD_STT_API_KEY"
remote_api_key_secret = ""  # or the name of a stored secret (voxmd secret set <name>)

[llm]
base_url = "http://localhost:11434/v1"   # Ollama; for OpenAI use https://api.openai.com/v1
model = "qwen3:8b"
api_key_env = "VOXMD_API_KEY"
api_key_secret = ""         # or the name of a stored secret (voxmd secret set <name>); the variable wins
temperature = 0.2

[feedback]
sounds = true               # cues when recording starts, stops and for the result
notifications = true        # a desktop notification with the result

[control]
socket_path = ""            # empty: $XDG_RUNTIME_DIR/voxmd.sock, or a per-user file in the temporary directory

[output]
root = "~/Documents/VoxMD"
todos = "todos.md"
ideas = "project-ideas.md"
tech_notes = "tech-notes.md"
keep_audio_days = 7
machine_name = ""           # set a different name on every machine that shares `root` through iCloud/Dropbox
```

---

## 6. `Package.swift` sketch

> Original sketch of the full manifest, kept to show the intended target graph. The checked-in `Package.swift` is the
> source of truth (tools version, traits, linker settings); `CInputShim` has since been added (phase 3).

```swift
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "voxmd",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "voxmd", targets: ["voxmd"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/apple/swift-log", from: "1.6.0"),
        .package(url: "https://github.com/swift-server/async-http-client", from: "1.24.0"),
        .package(url: "https://github.com/LebJe/TOMLKit", from: "0.6.0"),
    ],
    targets: [
        .systemLibrary(name: "CWhisper"),
        .target(name: "CMiniaudio"),
        .target(name: "CInputShim"),                          // only linked on Linux (conditional below)
        .target(name: "VoxMDCore", dependencies: [.product(name: "Logging", package: "swift-log")]),
        .target(name: "VoxMDAudio", dependencies: ["VoxMDCore", "CMiniaudio"]),
        .target(name: "VoxMDWhisper", dependencies: ["VoxMDCore", "CWhisper"]),
        .target(name: "VoxMDLLM", dependencies: ["VoxMDCore",
                .product(name: "AsyncHTTPClient", package: "async-http-client")]),
        .target(name: "VoxMDStore", dependencies: ["VoxMDCore"]),
        .target(name: "VoxMDConfig", dependencies: [.product(name: "TOMLKit", package: "TOMLKit")]),
        .target(name: "VoxMDDBus"),
        .target(name: "VoxMDPlatform", dependencies: ["VoxMDCore", "VoxMDDBus",
                .target(name: "CInputShim", condition: .when(platforms: [.linux]))]),
        .executableTarget(name: "voxmd", dependencies: [
            "VoxMDCore", "VoxMDConfig", "VoxMDAudio", "VoxMDWhisper", "VoxMDLLM", "VoxMDStore", "VoxMDPlatform",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
        ]),
        .testTarget(name: "VoxMDCoreTests", dependencies: ["VoxMDCore", "VoxMDStore", "VoxMDLLM"]),
    ]
)
```

Note: in SwiftPM, `platforms:` only constrains the Apple side; Linux is supported separately. macOS-only frameworks
(`ApplicationServices`, `UserNotifications`) are guarded with `#if os(macOS)` and linked via
`linkerSettings: [.linkedFramework(..., .when(platforms: [.macOS]))]`.

---

## 7. Testing strategy
- **Unit:** `Pipeline` against fake `Transcriber` / `Organizer` / `NoteStore`; the state machine (short press, long
  press, queueing) with a deterministic clock.
- **LLM hardening:** malformed JSON, code-fenced replies, empty `items`, `json_schema` rejection → ladder
  fallback (recorded response fixtures, no network).
- **Store:** concurrent writers (two processes), partial writes, appending to an existing file, duplicate IDs.
- **STT:** a small multilingual WAV fixture with a WER threshold (`small` model only, optional in CI).
- **Integration:** `voxmd transcribe sample.wav` → Markdown output in a temporary directory.
- **CI:** macOS runner + Ubuntu runner (Swift Docker image); Linux CI has no audio or input devices, so it covers
  build and pure-logic tests only.

---

## 8. Roadmap

| Phase | Scope | Exit criterion |
|---|---|---|
| **0 – Skeleton** ✅ | Package.swift, `Core` protocols, Pipeline + Coordinator with fakes, Markdown store + file journal, TOML config, `voxmd config` | `swift test` green on macOS; Linux covered by the CI workflow (not yet run) |
| **1 – End to end from a file** ✅ | `RemoteTranscriber` and whisper.cpp, LLM client, `voxmd transcribe file.wav`, `voxmd retry` | WAV → correct Markdown (verified against a mock server; quality with real models not yet evaluated) |
| **2 – macOS live** ✅ | miniaudio recording, `CGEventTap`, permissions, notifications, LaunchAgent, `voxmd run` / `doctor` / `service` | Hold Right Option → note appears within moments (verified by hand: a real Right Option press recorded 5.6 s, which reached stand-in transcription and LLM servers and ended as a to-do in `todos.md`; a real model and LLM then worked too, see the research notes) |
| **3 – Linux live** ✅ (not hand-tested) | evdev hotkey, socket trigger, systemd unit, `doctor` | Same flow on Linux (verified in a container with a virtual keyboard and on a Fedora VM under a real systemd, not on a desktop with a physical keyboard and microphone; see the research notes) |
| **4 – Polish** ✅ (portal not tried on a desktop) | VAD tuning, menu-bar icon, Keychain/libsecret, `retry` UX, XDG GlobalShortcuts portal | Ready for daily use |

---

## 9. Open risks and decision points
1. **whisper.cpp without SwiftPM support:** the CMake + `systemLibrary` route adds a build step for local
   transcription (`Scripts/build-whisper.sh`, then `--traits Whisper`). Vendoring the sources as a C++ target is possible but
   fragile because of ggml backend flags, so it is not recommended initially.
2. **Hotkey on Wayland:** evdev requires `input` group membership (this must be stated clearly at first setup). The
   portal route depends on the compositor and has not been tried on a real desktop.
3. **Whisper accuracy** is very sensitive to model size and language; compare `small` against `large-v3-turbo` on
   real speech in phase 1.
4. **LLM categorization quality** varies with small local models; few-shot examples will be added to the prompt and
   made customizable in config.
5. **Swift 6 strict concurrency:** C callbacks and the blocking `whisper_full` call need care at `Sendable`
   boundaries; the whisper.cpp context is confined to one serial queue.
6. **Output files in a synced folder:** with the default shared files, two machines appending before the sync service
   has caught up produce a conflict, which the service resolves its own way (typically a conflicted copy). That is
   why `machine_name` exists, but it is opt-in: voxmd cannot tell that a folder is synced, only hint at it when it
   finds another machine's inbox. What remains with it set: editing another machine's file by hand (ticking a box
   in Obsidian) while that machine appends to it. Nothing on the writing side can prevent that, because the writer
   cannot know about an edit the sync service has not delivered yet; only write-once files would, at the price of a
   very different layout. voxmd therefore detects the conflicted copies the service leaves behind and says so. The
   name claim no longer depends on the sync service having delivered a claim before the first write: a race is
   resolved once the files have arrived, at the cost of the losing machine having written some notes meanwhile.

## 10. Research notes (verified 2026-12-15)
- whisper.cpp latest release is **v1.9.6** (2026-11-23); this tag has no root `Package.swift`, and the README points
  to `whisper.spm` and the XCFramework for Swift.
- The SwiftWhisper repository's last push was **2024-05-23**.
- WhisperKit / argmax-oss-swift documents no Linux support; its Linux build on Swift Package Index appears to fail
  with Swift 6.4.
- The XDG GlobalShortcuts portal defines `Activated` / `Deactivated` signals; it is available on GNOME, KDE Plasma
  and Hyprland, not on Sway / wlroots. Checked 2026-12-21 against the xdg-desktop-portal sources: the portal arrived in
  1.16.0, the host app registry in 1.19.4, and 1.21.0 made a non-empty app id a requirement for global shortcuts.
- Preferring AsyncHTTPClient over URLSession on Linux rests on community experience (anecdotes from older Swift
  versions); to be re-verified with the target Swift version in phase 1.
- Latest tags seen when the skeleton was created: swift-argument-parser 1.8.2, swift-log 1.18.0, TOMLKit 0.6.0,
  AsyncHTTPClient 1.37.1. The manifest pins lower bounds; `Package.resolved` is committed.
- miniaudio opened the built-in microphone of an Apple-silicon Mac as 16 kHz mono f32 and delivered the expected
  number of frames with a non-silent signal (phase 2).
- A hands-on `voxmd run` with a real Right Option press worked end to end against local stand-in servers for
  transcription and the LLM, and `SIGTERM` ended the daemon cleanly after the recording had been filed.
- `voxmd run` also worked with the real `ggml-large-v3-turbo-q5_0` model (574 MB) and Ollama's `gemma4:e2b`:
  four Turkish recordings were transcribed and filed. The small LLM dropped details from a longer recording
  (times, tasks) and wrote English titles over Turkish text, so prompt tuning for small models is still open
  (risk 4).
- The LaunchAgent works: macOS attaches Input Monitoring to the `voxmd` binary itself, which has to be added by hand
  in System Settings (no prompt appeared for a launchd job); until then `voxmd run` exits with a usage error and
  launchd retries every 10 s. A recording made through the agent was filed as a to-do.
- Phase 3 was checked without a desktop. A virtual keyboard made through `/dev/uinput` (a `docker run --privileged`
  container; the tests skip themselves without it) feeds the evdev monitor press, release and auto-repeat events, a
  second keyboard plugged in later, one unplugged while the key is held, and two keyboards holding the key together.
  The built binary ran as `voxmd run` in a container (control socket, a second daemon refused, `doctor`, `SIGTERM`
  exiting 0 and removing the socket) and, statically linked, as a systemd user service on a Fedora VM: install,
  `systemd-analyze verify`, a path with spaces, restart after `SIGKILL`, and `systemctl stop` staying stopped. That run
  found the `SIGTERM` bug described under Service. What it cannot show is a real keyboard on a Wayland or X11
  desktop, a microphone, and `notify-send` / `canberra-gtk-play` (absent in both environments).
- **Phase 3 has not been hand-tested.** The author has not yet used the Linux flow with a physical keyboard, a
  microphone and a desktop session, so the exit criterion ("same flow on Linux") is met by automated and VM checks only.
  Still open: the hotkey on a real X11 and Wayland desktop (including `input` group setup), recording from a real
  microphone through PulseAudio or PipeWire, `notify-send` / `canberra-gtk-play` output, desktop shortcuts bound to
  `voxmd record`, and the systemd unit on a full login session. Treat Linux live recording as unverified until a hands-on
  run is recorded here, as was done for macOS in phase 2.
- **The rest of phase 4 was checked as follows.** `retry --list` and `retry <id>` ran against a
  throwaway notes folder and are covered by unit tests. The silence gate ran end to end with the real microphone: a
  recording below the threshold was journaled, never sent to the (unreachable) server, and ended as an empty entry. The
  VAD parameters are passed to whisper.cpp (the trait build compiles and its smoke tests pass) but were **not** tried
  with a Silero model on real speech, so the defaults are whisper.cpp's, not tuned. The Keychain store was exercised
  with a real round trip (`VOXMD_TEST_KEYCHAIN=1`) and through `voxmd secret set|status|delete`; the `secret-tool` path
  is only tested against a fake runner, not against a real GNOME Keyring or KWallet. The menu-bar icon was watched on a
  Mac: it appears, turns red while recording, shows the filing state and returns to idle, a click starts AppKit's menu
  tracking, and `SIGTERM` still ends a release build with status 0. What was not seen is the menu's contents (screen
  capture does not include another process's menu window) or a click on its items; they are plain `NSMenuItem`s with
  target and action. The Linux build and the whole suite pass in a container, and the release binary ran there as
  `voxmd run` with `SIGTERM` ending it with status 0.
- **The portal backend was checked without a desktop.** Unit tests run the D-Bus client and the monitor against an
  in-process bus, including damaged messages. In a container the built daemon then ran against a real `dbus-daemon`
  with a stand-in portal written on libdbus (path and abstract sockets, activation on demand, a signal from another
  client ignored), and against the real xdg-desktop-portal 1.21.1 with a stand-in desktop backend behind it:
  registration, the app id reaching the backend, binding, press and release, a session closed by the desktop, a portal
  restart and `SIGTERM`. Still open: GNOME, KDE Plasma and Hyprland themselves (their confirmation dialog, what they
  do with the suggested keys, KDE's `Deactivated` bug) and the service starting with a real graphical session.
- Fixed on the way: with AsyncHTTPClient's macOS default, a refused connection was waited out for the whole request
  timeout instead of failing, which left a recording "filing" for a minute or two when Ollama or the Whisper server
  was down.
