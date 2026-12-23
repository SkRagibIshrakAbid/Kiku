<div align="center">

<img src="Resources/AppIcon.png" width="128" alt="Kiku icon">

# Kiku

**Live captions and translation for your Mac, fully on-device.**

*Kiku (聞く) means "to listen".*

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-required-0A84FF)
![Swift](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)
![On-device](https://img.shields.io/badge/cloud-none-2EA44F)

</div>

Kiku listens to **what your Mac is playing** (a call, a video, any app) or to **a microphone** (a conversation in the room). It shows what's said, sentence by sentence, with a translation underneath. Japanese → English is the default; pick other languages in the toolbar.

No accounts, no API keys, no cloud: speech recognition, translation and summaries all run on your Mac.

---

## ✨ Features

| | |
|---|---|
| ⚡ **Low delay, three steps** | The original text appears while it's spoken, a quick Apple translation follows, and a local LLM's refined version replaces it about a second after the phrase ends. |
| 💬 **Clean lines in group talk** | One sentence per line. Reactions like うん or そうそう go on their own small line, so the sentence they interrupted stays whole: `↳ うん · Yeah.` |
| 🧠 **Context-aware translation** | The LLM sees the conversation so far, so dropped subjects (「行ってきました」) come out as the right "I", "she" or "they". Add names and terms in the glossary. |
| 🗂️ **Sessions, like chats** | Every recording goes into a session in the sidebar, searchable and grouped by day. Start a new one, or **Continue** an older one. |
| 📝 **Live summary** | While you record, the local model updates the summary every minute. When you stop, it writes the full one: an overview, key points, decisions and to-dos, and names and terms, plus a title for the session. |
| 💭 **Questions while you listen** | Kiku listens along and notes the questions that come to mind ("Why do they ship it by sea?"), plus the ones people ask aloud. Each stays open until the conversation answers it, then shows the answer. Answers are updated if plans change. |
| 🎙️ **Microphone level** | Quiet voices are raised and loud ones lowered automatically, or set the level yourself, also while recording. Your Mac's own input volume isn't touched. |
| 🌐 **Many languages** | Choose the spoken language and the target language, like a translator app: **[spoken ▾] ⇄ [translate into ▾]**. |
| 🪟 **Floating captions** | An always-on-top caption strip that works over full-screen video. Click **Captions** in the toolbar, and pick which display it appears on. |
| 🔒 **Stays on your Mac** | Sessions are plain JSON files on your Mac, and audio is never saved. Export any session as Markdown. |

## 📥 Download

**You need** an Apple Silicon Mac with macOS 26 or newer. For the local model: 25 GB of free disk space, and 32 GB RAM is recommended.

1. Download **`Kiku-x.y.dmg`** from [Releases](../../releases/latest), open it, and drag **Kiku** to **Applications**.
2. **The first time you open it**, macOS says it can't check Kiku for malicious software, because Kiku isn't signed with a paid Apple Developer ID. Click **Done**, then open **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to Kiku. You only do this once.
   <details><summary>Or with one Terminal command</summary>

   ```bash
   xattr -dr com.apple.quarantine /Applications/Kiku.app
   ```
   </details>
3. Kiku offers to **download the local model** (optional, about 17 GB; if it's interrupted, the parts already finished are kept). It refines translations and writes the summaries. Until then, or if you skip it, Kiku translates with Apple Translation.

**First recording**
1. Pick what to listen to in the toolbar: all system audio, one app (e.g. Zoom or Chrome), or a microphone.
2. Press **Record** (⌘R). The first time, macOS asks for *Screen & System Audio Recording* (audio only) or *Microphone* access.
3. If the translation pack for your languages isn't installed yet, macOS offers to download it.

**Uninstall:** **Settings → General → Uninstall Kiku…** deletes everything Kiku downloaded or created and moves the app to the Trash. You choose whether your sessions are kept.

## ⌨️ Shortcuts

| Shortcut | Action |
|---|---|
| ⌘R | Start or stop recording |
| ⇧⌘R | Record in a new session |
| ⌘N | New session |
| ⌥⌘S | Show or hide the summary |
| ⌥⌘U | Show or hide the questions |
| ⌥⌘O | Show or hide the floating captions |
| ⇧⌘E | Export the session as Markdown |

## ⚙️ How it works

```mermaid
flowchart LR
    A["🔊 System audio / 🎙️ mic"] --> B["Apple SpeechAnalyzer<br/>on-device speech-to-text"]
    B --> C["Sentence builder<br/>sentences + reactions"]
    B -- live text --> D["Apple Translation<br/>quick translation"]
    C --> E["Local LLM · Qwen3-30B-A3B<br/>refined, with context"]
    E --> F["Session"]
    D --> F
    F -- every minute --> H["Local LLM<br/>live summary + questions"]
    F -- recording stops --> G["Local LLM<br/>full summary + title"]
```

**The check every minute** reads only the new lines, plus the summary so far and the most recent lines. Re-reading everything would hold up the captions more and more (about 10 s after an hour), and the new lines alone would let earlier facts slip out of the summary. The full summary after **Stop** is written from the conversation itself, and questions still open are then looked up in all of it. Turn the checks off in **Settings → Translation**.

## 🌐 Languages

- **Spoken languages:** whatever Apple's on-device speech recognition supports on your Mac, about 45 of them: Japanese, English, Chinese, Cantonese, Korean, Spanish, French, German, Italian, Portuguese, Hindi and more. A language's model downloads the first time you use it (marked ↓).
- **Translate into:** the languages Apple Translation supports. Pairs Apple can't translate are marked *local model only*; the LLM translates those alone.
- **⇄** swaps the two, when the target language can also be recognised as speech.
- **Reaction lines:** reactions get their own lines in Japanese, English, Chinese, Korean, Spanish, French and German. Other languages are still split into sentences.
- **Summaries and titles** are written in the language you translate into. Each recording remembers its own languages.

To see what your Mac offers, run:
```bash
/Applications/Kiku.app/Contents/MacOS/Kiku --list-languages
```

## 📁 What goes where

| What | Where |
|---|---|
| App | `/Applications/Kiku.app` (from the disk image) or `~/Applications/Kiku.app` (built from source) |
| uv, Python, mlx-lm, LLM weights | `~/Library/Application Support/Kiku/` |
| **Your sessions** | `~/Library/Application Support/Kiku/Sessions/` |
| Settings | `~/Library/Preferences/com.local.kiku.plist` |
| Logs | `~/Library/Logs/Kiku/` |
| Build files | `.build/` in this folder |
| Speech models | managed by macOS; released by the uninstaller |
| Translation packs | shared with macOS; remove them in System Settings → General → Language & Region → Translation Languages |

**Settings → General → Uninstall Kiku…** (or `scripts/uninstall.sh`) removes all of these except Apple's translation packs and the Command Line Tools. Your sessions are deleted only if you say yes; if you keep them, reinstalling picks them up again.

## 🩺 Troubleshooting

<details>
<summary><b>The level meter doesn't move</b></summary>

Open System Settings → Privacy & Security → *Screen & System Audio Recording* (or *Microphone*) and enable Kiku. After a rebuild, macOS may ask again, because the app has an ad-hoc signature.
</details>

<details>
<summary><b>"Local model failed"</b></summary>

See `~/Library/Logs/Kiku/llm-server.log`. Remove the local model and download it again in **Settings → Translation** (or run `scripts/setup.sh`); this repairs a missing model or Python environment. The download log is `~/Library/Logs/Kiku/model-install.log`.
</details>

<details>
<summary><b>Captions lag during fast talk</b></summary>

When the LLM falls behind, older lines keep their quick Apple translation so the newest line stays current.
</details>

## 🛠️ Build from source

You need the Xcode Command Line Tools (`xcode-select --install`); full Xcode isn't needed.

**Build** the app and set up the local model (safe to run again at any time):
```bash
scripts/setup.sh
```

**Start** the app (it rebuilds first if the code changed):
```bash
scripts/run.sh
```

**Build the disk image** `dist/Kiku-<version>.dmg` for a release:
```bash
scripts/package.sh
```

**Remove** everything, including the build files. It asks before deleting your saved sessions:
```bash
scripts/uninstall.sh
```

<details>
<summary><b>Setup and uninstall options</b></summary>

| Command | What it does |
|---|---|
| `setup.sh --model <hf-id>` | Use another MLX model, e.g. `mlx-community/Qwen3-14B-4bit` (smaller, ~8 GB) |
| `setup.sh --no-llm` | Skip the local model; use Apple Translation only |
| `setup.sh --rebuild` | Force rebuilding the app |
| `uninstall.sh --yes` | Don't ask; your saved sessions are **kept** |
| `uninstall.sh --yes --delete-sessions` | Don't ask; delete saved sessions too |
| `uninstall.sh --keep-sessions` | Never touch saved sessions |
| `uninstall.sh --purge-source` | Also delete this source folder |

</details>

### Testing

**Run an audio file through the pipeline** (speech-to-text, sentences, translation) and print the lines with timings:
```bash
~/Applications/Kiku.app/Contents/MacOS/Kiku --transcribe-file audio.wav
```
- `--no-translate`: lines only
- `--from en-US --to ja`: other languages
- `--test-sentences`, `--test-gain`, `--test-notes`: built-in checks of the sentence builder, the microphone level and the live notes
- `--test-notes transcript.txt`: run a text transcript through the live notes, one check per block (separate blocks with a blank line). Kiku must be running with the local model ready.

**Try the whole app without audio permissions.** This plays a file at 3× speed into a new session; add `--continue` to use the latest session instead, or `-demoSpeed 1` for normal speed:
```bash
open ~/Applications/Kiku.app --args --demo-session /path/to/audio.wav
```

<details>
<summary><b>Project layout</b></summary>

```
Package.swift                 Swift package, no dependencies
Resources/                    Info.plist, app icon, install-model.sh (the model download, shared by the app and setup.sh)
Sources/Kiku/
  App.swift                   app, menus and shortcuts, menu bar, command-line flags
  Engine.swift                the pipeline: capture → speech-to-text → sentences → translation
  Audio/                      Core Audio process tap, microphone and its level, format conversion
  Speech/                     SpeechAnalyzer, SentenceBuilder (sentences and reactions per language)
  Translation/                Apple Translation, mlx_lm.server, LLM client, summarizer, live notes, language lists
  Model/                      sessions, recordings, storage, paths
  UI/                         main window, sidebar, conversation, summary, questions, floating captions, settings
scripts/                      setup.sh, run.sh, package.sh (the disk image), uninstall.sh, common.sh (every path)
```
</details>
