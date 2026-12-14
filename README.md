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
| 📝 **Automatic summaries** | When you stop, the local model writes an overview, key points, decisions and to-dos, and names and terms, then gives the session a title. It's updated after every later recording. |
| 🌐 **Many languages** | Choose the spoken language and the target language, like a translator app: **[spoken ▾] ⇄ [translate into ▾]**. |
| 🪟 **Floating captions** | An always-on-top caption strip that works over full-screen video. Click **Captions** in the toolbar, and pick which display it appears on. |
| 🔒 **Stays on your Mac** | Sessions are plain JSON files on your Mac, and audio is never saved. Export any session as Markdown. |

## 🚀 Quick start

**You need:**
- an Apple Silicon Mac with macOS 26 or newer (32 GB RAM recommended for the default LLM)
- the Xcode Command Line Tools: `xcode-select --install` (full Xcode isn't needed)
- about 25 GB of free disk space, or 4 GB without the LLM

**Install** everything (safe to run again at any time):
```bash
scripts/setup.sh
```

**Start** the app (it rebuilds first if the code changed):
```bash
scripts/run.sh
```

**Remove** the app and everything it downloaded. It asks before deleting your saved sessions:
```bash
scripts/uninstall.sh
```

**First run:**
1. Pick what to listen to in the toolbar: all system audio, one app (e.g. Zoom or Chrome), or a microphone.
2. Press **Record** (⌘R). macOS asks for *Screen & System Audio Recording* (audio only) or *Microphone* access the first time.
3. If the translation pack for your languages isn't installed yet, macOS offers to download it.

<details>
<summary><b>Setup and uninstall options</b></summary>

| Command | What it does |
|---|---|
| `setup.sh --model <hf-id>` | Use another MLX model, e.g. `mlx-community/Qwen3-14B-4bit` (smaller, ~8 GB) |
| `setup.sh --no-llm` | Skip the LLM; use Apple Translation only |
| `setup.sh --rebuild` | Force rebuilding the app |
| `uninstall.sh --yes` | Don't ask; your saved sessions are **kept** |
| `uninstall.sh --yes --delete-sessions` | Don't ask; delete saved sessions too |
| `uninstall.sh --keep-sessions` | Never touch saved sessions |
| `uninstall.sh --purge-source` | Also delete this source folder |

</details>

> [!NOTE]
> **Formerly LiveTranslate.** Running `scripts/setup.sh` or `scripts/run.sh` once moves the old app's models, sessions and settings to Kiku (nothing is downloaded again). macOS then asks for audio access again, because the app's name changed.

## ⌨️ Shortcuts

| Shortcut | Action |
|---|---|
| ⌘R | Start or stop recording |
| ⇧⌘R | Record in a new session |
| ⌘N | New session |
| ⌥⌘S | Show or hide the summary |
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
    F -- recording stops --> G["Local LLM<br/>summary + title"]
```

## 🌐 Languages

- **Spoken languages:** whatever Apple's on-device speech recognition supports on your Mac, about 45 of them: Japanese, English, Chinese, Cantonese, Korean, Spanish, French, German, Italian, Portuguese, Hindi and more. A language's model downloads the first time you use it (marked ↓).
- **Translate into:** the languages Apple Translation supports. Pairs Apple can't translate are marked *local model only*; the LLM translates those alone.
- **⇄** swaps the two, when the target language can also be recognised as speech.
- **Reaction lines:** reactions get their own lines in Japanese, English, Chinese, Korean, Spanish, French and German. Other languages are still split into sentences.
- **Summaries and titles** are written in the language you translate into. Each recording remembers its own languages.

To see what your Mac offers, run:
```bash
~/Applications/Kiku.app/Contents/MacOS/Kiku --list-languages
```

## 📁 What goes where

| What | Where |
|---|---|
| App | `~/Applications/Kiku.app` |
| uv, Python, mlx-lm, LLM weights | `~/Library/Application Support/Kiku/` |
| **Your sessions** | `~/Library/Application Support/Kiku/Sessions/` |
| Settings | `~/Library/Preferences/com.local.kiku.plist` |
| Logs | `~/Library/Logs/Kiku/` |
| Build files | `.build/` in this folder |
| Transcripts from older versions | `~/Documents/LiveTranslate/` |
| Speech models | managed by macOS; released by the uninstaller |
| Translation packs | shared with macOS; remove them in System Settings → General → Language & Region → Translation Languages |

`uninstall.sh` removes all of these except Apple's translation packs and the Command Line Tools. Your sessions are deleted only if you say yes; if you keep them, reinstalling picks them up again.

## 🩺 Troubleshooting

<details>
<summary><b>The level meter doesn't move</b></summary>

Open System Settings → Privacy & Security → *Screen & System Audio Recording* (or *Microphone*) and enable Kiku. After a rebuild, macOS may ask again, because the app has an ad-hoc signature.
</details>

<details>
<summary><b>"Local model failed"</b></summary>

See `~/Library/Logs/Kiku/llm-server.log`. Running `scripts/setup.sh` again repairs a missing model or Python environment.
</details>

<details>
<summary><b>Captions lag during fast talk</b></summary>

When the LLM falls behind, older lines keep their quick Apple translation so the newest line stays current.
</details>

## 🛠️ Development

**Run an audio file through the pipeline** (speech-to-text, sentences, translation) and print the lines with timings:
```bash
~/Applications/Kiku.app/Contents/MacOS/Kiku --transcribe-file audio.wav
```
- `--no-translate`: lines only
- `--from en-US --to ja`: other languages
- `--test-sentences`: the sentence builder's built-in checks

**Try the whole app without audio permissions.** This plays a file at 3× speed into a new session; add `--continue` to use the latest session instead:
```bash
open ~/Applications/Kiku.app --args --demo-session /path/to/audio.wav
```

<details>
<summary><b>Project layout</b></summary>

```
Package.swift                 Swift package, no dependencies
Resources/                    Info.plist (bundle id, privacy texts), app icon
Sources/Kiku/
  App.swift                   app, menus and shortcuts, menu bar, command-line flags
  Engine.swift                the pipeline: capture → speech-to-text → sentences → translation
  Audio/                      Core Audio process tap, microphone, format conversion
  Speech/                     SpeechAnalyzer, SentenceBuilder (sentences and reactions per language)
  Translation/                Apple Translation, mlx_lm.server, LLM client, summarizer, language lists
  Model/                      sessions, recordings, storage, paths
  UI/                         main window, sidebar, conversation, summary, floating captions, settings
scripts/                      setup.sh, run.sh, uninstall.sh, common.sh (every path the app uses)
```
</details>
