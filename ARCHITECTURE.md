# VoxMD — Mimari ve Kütüphane Seçimleri

> Bir kısayol tuşuna basılı tut → konuş → bırak. Ses yerelde Whisper ile metne dökülür, OpenAI uyumlu bir LLM metni
> **Yapılacaklar / Proje Fikirleri / Teknik Notlar** olarak ayırır ve temiz Markdown dosyalarına ekler.

Hedef platformlar: **macOS (arm64 öncelikli)** ve **Linux (x86_64 / arm64)**. Dil: **Swift 6** (geliştirme makinesinde 6.4.2).

---

## 1. Karar özeti

| Alan | Seçim | Neden / not |
|---|---|---|
| Dil / eşzamanlılık | Swift 6, structured concurrency (`actor`, `AsyncStream`) | Hotkey → kayıt → STT → LLM → dosya zinciri doğal olarak asenkron |
| Paketleme | SwiftPM (tek paket, çok hedef) | İki platformda da aynı build |
| STT | **whisper.cpp** (C API, Swift'ten doğrudan çağrı) | Linux + macOS, Metal/Accelerate (mac), CPU/Vulkan/CUDA (Linux). WhisperKit Apple'a özel olduğu için elendi |
| Ses yakalama | **miniaudio** (tek header C hedefi) | CoreAudio / PulseAudio / ALSA / PipeWire üzerinden tek API; 16 kHz mono f32 doğrudan istenebilir |
| Global kısayol (basılı tut) | Platforma özel: macOS `CGEventTap`, Linux `evdev` (+ opsiyonel portal) | "Tut-konuş" için **basma ve bırakma** olayı şart; çoğu hazır kütüphane bunu vermiyor |
| LLM | OpenAI uyumlu `/v1/chat/completions`, **ince kendi istemcimiz** | Ollama, LM Studio, llama.cpp server, OpenRouter, OpenAI hepsi aynı arayüz; sadece chat + yapılandırılmış çıktı lazım |
| HTTP | **AsyncHTTPClient** (swift-nio) | Linux'ta `URLSession` (FoundationNetworking, libcurl) tarihsel olarak sorunlu; iki platformda aynı davranış |
| CLI | **swift-argument-parser** | Standart |
| Yapılandırma | **TOML** (TOMLKit) | İnsan okur/yazar, yorum satırı destekler |
| Log | **swift-log** | Backend değiştirilebilir (stderr, journald/os_log) |
| Test | **swift-testing** | Swift 6 ile gelir |
| Çıktı | Düz Markdown + `flock` + atomik yazma | Obsidian / herhangi bir editörle uyumlu |

Bilinçli olarak **kullanılmayanlar**: `WhisperKit` (Linux yok), `SwiftWhisper` (son commit 2024-05, whisper.cpp'yi eski haliyle vendor ediyor), `MacPaw/OpenAI` (gereksiz ağır, tek endpoint için), `KeyboardShortcuts` (yalnızca modifier+tuş kombinasyonu, UI kaydedici odaklı, Linux yok), `AudioKit` (Apple'a özel).

---

## 2. Üst düzey akış

```
 ┌───────────────┐  press/release   ┌──────────────┐
 │ HotkeyMonitor │ ───────────────▶ │  Coordinator │  (actor, durum makinesi)
 │ (mac / linux) │                  └──────┬───────┘
 └───────────────┘                         │ start / stop
                                           ▼
                                  ┌────────────────┐   PCM f32 16 kHz mono
                                  │ AudioRecorder  │ ───────────────┐
                                  │ (miniaudio)    │                │
                                  └────────────────┘                ▼
                                                           ┌────────────────┐
                                                           │  Journal       │  ham ses + transkript diske yazılır
                                                           │  (inbox/*.json)│  (hiçbir şey kaybolmasın)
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
                                  Notifier (ses/bildirim) ◀── Coordinator olayları
```

**Dayanıklılık ilkesi:** Önce yaz, sonra işle. Kayıt biter bitmez ses (WAV) ve transkript `inbox/` altına düşer. LLM erişilemezse veya yanıt bozuksa kayıt `pending` kalır ve `voxmd retry` / sonraki açılışta yeniden denenir. Kullanıcının söylediği hiçbir şey sessizce kaybolmaz.

---

## 3. SwiftPM hedefleri

```
voxmd/
├── Package.swift
├── ARCHITECTURE.md
├── Vendor/
│   ├── whisper.cpp/            # git submodule (sabit tag, ör. v1.9.6)
│   └── miniaudio/              # miniaudio.h
├── Scripts/
│   └── build-whisper.sh        # CMake ile statik libwhisper/libggml üretir (mac + linux)
├── Sources/
│   ├── CWhisper/               # systemLibrary/modulemap: whisper.h → Swift
│   ├── CMiniaudio/             # miniaudio.h + ince C shim (callback → ring buffer)
│   ├── CInputShim/             # (yalnızca Linux) <linux/input.h> makroları/ioctl için C shim
│   ├── VoxMDCore/              # saf Swift: modeller, protokoller, Pipeline, Config, Prompt
│   ├── VoxMDAudio/             # MiniaudioRecorder, WAV yazıcı
│   ├── VoxMDWhisper/           # WhisperTranscriber (+ RemoteTranscriber)
│   ├── VoxMDLLM/               # OpenAICompatibleOrganizer, şema, sağlamlaştırma
│   ├── VoxMDStore/             # MarkdownStore, Journal, dosya kilidi
│   ├── VoxMDPlatform/          # HotkeyMonitor/Notifier protokolleri + #if os() fabrikası
│   │   ├── macOS/              # CGEventTap, UNUserNotification, izin kontrolleri
│   │   └── Linux/              # evdev, notify-send / D-Bus, (opsiyonel) portal
│   └── voxmd/                  # çalıştırılabilir: argument-parser komutları + daemon
└── Tests/
```

Bağımlılık yönü: `voxmd → {Platform, Audio, Whisper, LLM, Store} → Core`. `Core` hiçbir C kütüphanesini ve platform API'sini bilmez; tüm dış dünya protokol arkasındadır, bu yüzden Pipeline testleri sahte (fake) bileşenlerle koşar.

### Çekirdek protokoller (`VoxMDCore`)

```swift
public enum HotkeyEvent: Sendable { case pressed, released }

public protocol HotkeyMonitor: Sendable {
    /// Tuş basılı/bırakıldı olaylarını akış olarak verir.
    func events() -> AsyncStream<HotkeyEvent>
}

public protocol AudioRecorder: Sendable {
    func start() async throws
    /// 16 kHz, mono, Float32 örnekler
    func stop() async throws -> AudioClip
}

public protocol Transcriber: Sendable {
    func transcribe(_ clip: AudioClip, hints: TranscriptionHints) async throws -> Transcript
}

public protocol Organizer: Sendable {
    func organize(_ transcript: Transcript) async throws -> [NoteItem]
}

public enum Category: String, Codable, Sendable { case todo, idea, techNote = "tech_note" }

public struct NoteItem: Codable, Sendable {
    public var category: Category
    public var title: String          // kısa başlık
    public var body: String           // temizlenmiş içerik
    public var tags: [String]
    public var project: String?       // fikir/not bir projeye aitse
    public var due: String?           // "yarın", "cuma" gibi ifade geçtiyse ham metin
}

public protocol NoteStore: Sendable {
    func append(_ items: [NoteItem], source: Transcript) async throws
}
```

---

## 4. Bileşen detayları

### 4.1 Global kısayol (en riskli parça)

İhtiyaç: **tek tuşa basılı tutma** (ör. Sağ Option / F13 / CapsLock). Basma + bırakma ayrı olay olmalı.

**macOS — `CGEventTap`** (ApplicationServices, 3. parti bağımlılık yok)
- Modifier-only tuşlar için `flagsChanged`, normal tuşlar için `keyDown/keyUp` dinlenir. Otomatik tekrar eden `keyDown`'lar yok sayılır.
- İzinler: **Input Monitoring** ve **Mikrofon** (ilk açılışta yönlendirme + `voxmd doctor` kontrolü).
- Tap kendi `CFRunLoop`'unda bir thread'de koşar, olaylar `AsyncStream`'e köprülenir.
- Alternatif (izin istemeyen): Carbon `RegisterEventHotKey` basma/bırakmayı verir ama modifier-only tuş desteklemez; yedek olarak tutulabilir.

**Linux — iki katmanlı strateji**
1. **evdev (varsayılan):** `/dev/input/event*` okunur (`struct input_event`; `EV_KEY` value 1=bas, 0=bırak, 2=tekrar). X11/Wayland'dan bağımsız çalışır; tek şart kullanıcının `input` grubunda olması. `ioctl` makroları Swift'e import edilemediği için küçük bir `CInputShim` C hedefi gerekir. Klavye cihazları `EVIOCGBIT` ile süzülür, hot-plug için inotify izlenir.
2. **XDG GlobalShortcuts portal (opsiyonel, Faz 3):** `Activated` / `Deactivated` sinyalleri tam olarak tut-konuş'a karşılık gelir ve izin/grup gerektirmez. Ancak yalnızca GNOME, KDE Plasma ve Hyprland portal arka uçlarında var; Sway ve çoğu wlroots kompozitöründe yok, ayrıca KDE'de başka tuş bırakılınca `Deactivated` gelmesi gibi hata raporları var — bu yüzden varsayılan yapmıyoruz.
3. **Yedek (kompozitör bağlamaları için):** `voxmd record start` / `voxmd record stop` komutları daemon'a Unix socket üzerinden iletir. Kullanıcı bunları kendi WM kısayoluna (ör. Sway/Hyprland `bindsym`/`bind`; basma ve bırakma ayrı bağlanabiliyorsa tut-konuş, değilse toggle) bağlayabilir; toggle modu (bir bas başla, bir bas bitir) de aynı kanaldan çalışır.

Ortak davranış (Coordinator durum makinesi): `idle → recording → processing → idle`. 300 ms'den kısa basışlar yanlışlıkla sayılıp atılır; üst sınır (varsayılan 120 sn) aşılınca otomatik bitirilir; `processing` sırasında yeni kayıt kuyruğa girer.

### 4.2 Ses yakalama — miniaudio
- Tek `miniaudio.h`, `CMiniaudio` C hedefinde derlenir; backend'ler otomatik seçilir (macOS: CoreAudio, Linux: PulseAudio/PipeWire-pulse/ALSA).
- Cihaz doğrudan **16 kHz, mono, f32** olarak açılır (miniaudio yeniden örnekleme yapar) → Whisper'ın beklediği formata ek dönüşüm yok.
- Callback içinde Swift çağrısı yapılmaz; C shim kilitsiz ring buffer'a yazar, Swift tarafı `stop()`'ta boşaltır. Kayıt süresi boyunca bellek tavanı (120 sn ≈ 7,7 MB) küçüktür.
- Başlangıçta 150–250 ms'lik **pre-roll** istenirse cihaz sıcak tutulabilir; ilk sürümde her basışta açılıp kapanır (basit ve mikrofon göstergesi dürüst kalır).

### 4.3 STT — whisper.cpp
- **Entegrasyon:** whisper.cpp v1.9.6'nın (2026-11-23) kökünde artık `Package.swift` yok; resmî yollar CMake ve macOS için XCFramework. Bu yüzden:
  - `Scripts/build-whisper.sh` whisper.cpp'yi CMake ile **statik** derler (mac: Metal + Accelerate, Linux: CPU; `-DGGML_VULKAN=1` / `-DGGML_CUDA=1` isteğe bağlı),
  - `CWhisper` bir `systemLibrary` hedefi (modulemap + `whisper.h`) olarak bu çıktıyı bağlar.
  - Alternatif: macOS'ta release XCFramework'ünü `binaryTarget` ile kullanmak. Linux için yine CMake gerekir; iki yol yerine tek yol (CMake) tercih edildi.
- **Çağrı:** `whisper_init_from_file_with_params` bir kez, daemon ömrü boyunca **sıcak tutulur** (model yükleme her kayıtta ~saniyeler sürer). `whisper_full` bloklayıcıdır → özel bir `DispatchQueue`/thread üzerinde çalıştırılıp `async` arayüze sarılır; aynı anda tek çıkarım.
- **Model:** Türkçe için varsayılan öneri `ggml-large-v3-turbo-q5_0` (~0,6 GB); düşük kaynak için `small`. Config'ten seçilir, `voxmd models pull <ad>` ile indirilir (Hugging Face).
- **Dil:** `language = "tr"` sabitle (otomatik algılama kısa kayıtta kayabilir); Türkçe konuşurken İngilizce teknik terimler karıştığı için `initial_prompt` ile sözlük ipucu ver (proje adları, "SwiftPM", "Kubernetes" vb.).
- **VAD:** whisper.cpp'nin Silero VAD desteği açılır; "dağınık konuşma"daki sessizlikler ve Whisper'ın sessizlikte uydurduğu metin (halüsinasyon) kırpılır.
- **Yedek uygulama:** `RemoteTranscriber` aynı protokolü `POST /v1/audio/transcriptions` (whisper-server / faster-whisper-server / OpenAI uyumlu) ile gerçekler. C entegrasyonu gecikirse MVP bununla yürür.

### 4.4 LLM düzenleyici — OpenAI uyumlu istemci
- Yalnızca `POST {base_url}/chat/completions` (+ isteğe bağlı `GET /models` ile `doctor` kontrolü). Ayarlar: `base_url`, `model`, `api_key_env`, `timeout`, `temperature = 0.2`.
- **Yapılandırılmış çıktı kademesi** (sunucular farklı destekler):
  1. `response_format: {type: "json_schema", ...}` dene,
  2. reddedilirse `json_object`,
  3. o da olmazsa yalnızca prompt + toleranslı ayrıştırma (kod çiti/öncül metin ayıklama).
  Başarılı kademe `base_url` başına önbelleğe alınır.
- **Şema:** `{ "items": [NoteItem, ...] }`. Tek konuşma birden çok maddeye bölünebilir ("süt al, ayrıca şu uygulama fikrim var…").
- **Prompt ilkeleri (system):** dolgu sözcüklerini ve tekrarları temizle; anlamı ve dili değiştirme (Türkçe kalsın, teknik terimler olduğu gibi); emin değilsen `tech_note`; hiçbir şey uydurma; boş/anlamsız transkriptte `items: []` dön.
- **Gizlilik:** `base_url` yerel (Ollama/LM Studio/llama.cpp) ise hiçbir veri makineden çıkmaz; uzak ise yalnızca **metin** gider, ses asla. `doctor` bu durumu açıkça gösterir.
- API anahtarı config'e düz yazılmaz; `api_key_env` ile ortam değişkeninden okunur (Keychain/libsecret Faz 3).

### 4.5 Markdown deposu
Varsayılan kök: `~/Documents/VoxMD/` (ayarlanabilir).

```
VoxMD/
├── todos.md            # Yapılacaklar
├── project-ideas.md    # Proje Fikirleri
├── tech-notes.md       # Teknik Notlar
└── .voxmd/             # journal, ham transkriptler, WAV'lar (isteğe bağlı saklama süresi)
```

Biçim (ekleme sırası: yeni madde ilgili bölümün altına):

```markdown
# Yapılacaklar

## 2026-12-15
- [ ] Cuma'ya kadar fatura ödemesini yap  <!-- vx:01JF... 19:52 -->

# Proje Fikirleri
## 2026-12-15
### Sesle not alma aracı — `voxmd`
Tek tuşla konuşup Markdown'a dağıtan CLI…  <!-- vx:01JF... -->
```

- Her madde sonunda gizli yorumla **kimlik** (ULID + saat) → kopya önleme, `retry` sırasında çift yazmama ve ileride araçla güncelleme.
- Yazma: kök dosya `flock(LOCK_EX)` ile kilitlenir → geçici dosyaya yaz → `rename` (atomik). Kullanıcı Obsidian'da dosyayı açıkken de bozulma olmaz.
- Başlık/gün bölümü yoksa oluşturulur; mevcut içerik **asla yeniden yazılmaz**, yalnızca eklenir.

### 4.6 Daemon, CLI ve UX
Komutlar (`swift-argument-parser`):

| Komut | İş |
|---|---|
| `voxmd run` | Daemon (ön plan); hotkey dinler |
| `voxmd record start\|stop\|toggle` | Socket üzerinden harici tetikleme |
| `voxmd doctor` | İzinler, mikrofon, model dosyası, LLM erişimi, hotkey cihazı kontrolü |
| `voxmd models pull\|list` | Whisper modeli yönetimi |
| `voxmd retry` | Bekleyen kayıtları yeniden işle |
| `voxmd config init\|path` | Örnek TOML üret |
| `voxmd transcribe <wav>` | Dosyadan çalıştır (hata ayıklama / test) |

- **Servis:** macOS `LaunchAgent` plist, Linux `systemd --user` unit (`voxmd service install`).
- **Geri bildirim:** kayıt başlangıcı/bitişi için kısa ses ipucu, sonuç için bildirim (macOS `UNUserNotificationCenter`, Linux `notify-send`/D-Bus). Menü çubuğu simgesi (`NSStatusItem`) Faz 3'te, çekirdek bundan bağımsız.

---

## 5. Yapılandırma örneği (`~/.config/voxmd/config.toml`; macOS'ta `~/Library/Application Support/voxmd/`)

```toml
[hotkey]
key = "right_option"        # linux: "KEY_RIGHTALT" / "KEY_F13"
min_hold_ms = 300
max_record_seconds = 120

[audio]
device = "default"

[whisper]
backend = "local"           # "local" | "remote"
model_path = "~/.local/share/voxmd/models/ggml-large-v3-turbo-q5_0.bin"
language = "tr"
vad = true
initial_prompt = "Swift, SwiftPM, Kubernetes, Whisper, Markdown"

[llm]
base_url = "http://localhost:11434/v1"   # Ollama; OpenAI için https://api.openai.com/v1
model = "qwen3:8b"
api_key_env = "VOXMD_API_KEY"
temperature = 0.2

[output]
root = "~/Documents/VoxMD"
todos = "todos.md"
ideas = "project-ideas.md"
tech_notes = "tech-notes.md"
keep_audio_days = 7
```

---

## 6. `Package.swift` taslağı

> Sürüm numaraları iskeleti kurarken `swift package resolve` ile doğrulanacak; aşağıdakiler yer tutucudur.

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
        .target(name: "CInputShim"),                          // yalnızca Linux'ta bağlanır (aşağıda koşullu)
        .target(name: "VoxMDCore", dependencies: [.product(name: "Logging", package: "swift-log")]),
        .target(name: "VoxMDAudio", dependencies: ["VoxMDCore", "CMiniaudio"]),
        .target(name: "VoxMDWhisper", dependencies: ["VoxMDCore", "CWhisper"]),
        .target(name: "VoxMDLLM", dependencies: ["VoxMDCore",
                .product(name: "AsyncHTTPClient", package: "async-http-client")]),
        .target(name: "VoxMDStore", dependencies: ["VoxMDCore"]),
        .target(name: "VoxMDPlatform", dependencies: ["VoxMDCore",
                .target(name: "CInputShim", condition: .when(platforms: [.linux]))]),
        .executableTarget(name: "voxmd", dependencies: [
            "VoxMDCore", "VoxMDAudio", "VoxMDWhisper", "VoxMDLLM", "VoxMDStore", "VoxMDPlatform",
            .product(name: "ArgumentParser", package: "swift-argument-parser"),
            .product(name: "TOMLKit", package: "TOMLKit"),
        ]),
        .testTarget(name: "VoxMDCoreTests", dependencies: ["VoxMDCore", "VoxMDStore", "VoxMDLLM"]),
    ]
)
```

Not: SwiftPM'de `platforms:` yalnızca Apple tarafını kısıtlar; Linux ayrıca desteklenir. macOS'a özel çerçeveler (`ApplicationServices`, `UserNotifications`) `#if os(macOS)` + `linkerSettings: [.linkedFramework(..., .when(platforms: [.macOS]))]` ile bağlanır.

---

## 7. Test stratejisi
- **Birim:** `Pipeline`, sahte `Transcriber/Organizer/NoteStore` ile; durum makinesi (kısa basış, uzun basış, kuyruklama) deterministik zamanlayıcıyla.
- **LLM sağlamlaştırma:** bozuk JSON, kod çitli yanıt, boş `items`, `json_schema` reddi → kademe düşüşü (kayıtlı yanıt fixture'ları, ağ yok).
- **Store:** eşzamanlı yazma (iki süreç), yarım yazma, mevcut dosyaya ekleme, kopya kimliği.
- **STT:** küçük Türkçe/İngilizce karışık WAV fixture + WER eşiği (yalnızca `small` model, CI'da opsiyonel).
- **Entegrasyon:** `voxmd transcribe sample.wav` → geçici dizinde Markdown çıktısı.
- **CI:** macOS runner + Ubuntu runner (Swift Docker imajı); Linux'ta ses/hotkey cihazı olmadığından yalnızca derleme + saf mantık testleri.

---

## 8. Yol haritası

| Faz | Kapsam | Çıkış ölçütü |
|---|---|---|
| **0 – İskelet** | Package.swift, `Core` protokolleri, Config, Store + Journal, sahte bileşenlerle Pipeline testleri | `swift test` iki platformda yeşil |
| **1 – Dosyadan uçtan uca** | `RemoteTranscriber` veya whisper.cpp, LLM istemcisi, `voxmd transcribe file.wav` | WAV → doğru Markdown |
| **2 – macOS canlı** | miniaudio kaydı, `CGEventTap`, izinler, bildirim, LaunchAgent | Sağ Option basılı tut → dakikalar içinde not |
| **3 – Linux canlı** | evdev hotkey, socket tetikleyici, systemd unit, `doctor` | Ubuntu'da aynı akış |
| **4 – Cila** | VAD ayarı, menü çubuğu, portal desteği, Keychain/libsecret, `retry` UX | Günlük kullanıma hazır |

---

## 9. Açık riskler ve karar noktaları
1. **whisper.cpp'nin SwiftPM'siz olması:** CMake + `systemLibrary` yolu ek build adımı demek; `swift build` tek başına yetmez (`Scripts/build-whisper.sh` önce çalışmalı). Gerekirse kaynakları C++ hedefi olarak vendor etmek mümkün ama ggml backend bayrakları nedeniyle kırılgan; ilk adımda önerilmez.
2. **Wayland'da hotkey:** evdev `input` grubu gerektirir (güvenlik açısından ilk kurulumda açıkça belirtilmeli). Portal yolu kompozitöre bağlı.
3. **Whisper'ın Türkçe kalitesi** model boyutuna çok duyarlı; kendi sesinizle `small` ↔ `large-v3-turbo` karşılaştırması Faz 1'de yapılmalı.
4. **LLM kategorizasyon kalitesi** küçük yerel modellerde değişken; few-shot örnekler prompt'a eklenecek ve `config`'ten özelleştirilebilir olacak.
5. **Swift 6 katı eşzamanlılık:** C callback'leri ve `whisper_full` blokajı `Sendable` sınırlarında dikkat ister; C tarafı tek thread'e hapsedilecek.

## 10. Doğrulanan bilgiler (araştırma notu, 2026-12-15)
- whisper.cpp son sürüm **v1.9.6** (2026-11-23); bu etikette kök `Package.swift` yok, README Swift için `whisper.spm` ve XCFramework'ü gösteriyor.
- SwiftWhisper deposunun son push'u **2024-05-23**.
- WhisperKit / argmax-oss-swift için Linux desteği belgelenmiyor; Swift Package Index'te Swift 6.4 Linux derlemesi başarısız görünüyor.
- XDG GlobalShortcuts portalı `Activated`/`Deactivated` sinyallerini tanımlıyor; GNOME, KDE Plasma ve Hyprland'da mevcut, Sway/wlroots'ta yok.
- Linux'ta URLSession yerine AsyncHTTPClient tercihi topluluk deneyimine dayanıyor (eski Swift sürümlerinden anekdotlar); Faz 1'de hedef Swift sürümüyle doğrulanacak.
- Model boyutu (~0,6 GB), AsyncHTTPClient/TOMLKit/swift-log sürüm numaraları ve miniaudio'nun 16 kHz mono f32 yeniden örneklemesi **bu oturumda doğrulanmadı**; iskelet kurulurken kontrol edilecek.
