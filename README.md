# Kiku

*Kiku (聞く) means "to listen".*

Live captions and translation on your Mac (Japanese → English by default; pick other languages in the toolbar), from **computer audio** (calls, videos, any app) or a **microphone** (in-person conversations). Everything runs on this Mac: no accounts, API keys or cloud services.

## How it works

```
System audio tap / microphone ─► 16 kHz mono
   └─► Apple SpeechAnalyzer (the spoken language, on-device) ── live text
Finished phrases ─► sentence builder ─► one line per sentence, reactions (うん, そうそう) on their own small lines
Live text   ─► Apple Translation ─► grey translation straight away
Each phrase ─► local LLM (Qwen3-30B-A3B via mlx-lm) with the last 6 lines as context ─► final translation
Recording stops ─► local LLM ─► the session's summary and title
```

- **Sessions, like chats:** each Record press goes into a session, listed in the sidebar by day (Today, Yesterday, …) and searchable. Start a **new session** (⌘N, or ⇧⌘R to record into a new one straight away), or select an older one and press **Continue** to record more into it: each recording gets its own divider.
- **Summaries:** when a recording stops, the local model writes the session's summary, in the language you translate into (overview, key points, decisions and to-dos, names and terms) in the panel on the right (⌥⌘S), and gives the session a short title. After later recordings in the same session the summary is updated to cover everything. Rename a session yourself and its title stays.

- **Low delay in three steps:** the original text appears while it's being spoken, a quick translation from Apple Translation follows, and the LLM version replaces it about a second after the phrase ends. The bottom bar shows the measured delays.
- **Clean lines in group conversations:** each sentence gets its own line and translation. When someone chips in with a reaction (うん, そうそう, まじで, なるほど…) while another person is talking, the reaction goes on its own small line, and the sentence it interrupted stays whole: 「ステーキにも結構いろんな」 + 「うん」 + 「味があるじゃん。」 shows as one sentence plus `↳ うん · Yeah.`. A sentence that was cut off by a pause grows into one line when it continues, and is translated again as a whole.
- **Context-aware translation:** the LLM sees the conversation so far, so dropped subjects ("行ってきました") come out as the right "I", "she" or "they". Add names and terms in Settings → Translation → Glossary.
- **Floating captions:** an always-on-top strip that works over full-screen apps. Drag it anywhere.
- **Stored on this Mac only:** every session (conversation and summary) is a JSON file in `~/Library/Application Support/Kiku/Sessions/`. Right-click a session for Rename, Export as Markdown, Show in Finder, or Delete (moves it to the Trash).

## Requirements

- Apple Silicon Mac, macOS 26 or newer. 32 GB RAM is recommended for the default LLM; use `--no-llm` or a smaller model on smaller Macs.
- Xcode Command Line Tools (`xcode-select --install`). Full Xcode isn't needed.
- About 25 GB free disk space (about 4 GB with `--no-llm`).

## Set up, run, remove

```bash
scripts/setup.sh                 # install everything (re-run safely at any time)
scripts/run.sh                   # start the app (rebuilds if the code changed)
scripts/uninstall.sh             # remove the app; asks whether to delete your saved sessions too
```

Options:

| Command | What it does |
|---|---|
| `setup.sh --model <hf-id>` | Use another MLX model, e.g. `mlx-community/Qwen3-14B-4bit` (smaller, ~8 GB) |
| `setup.sh --no-llm` | Skip the LLM; use Apple Translation only |
| `setup.sh --rebuild` | Force rebuilding the app |
| `uninstall.sh --yes` | Don't ask; your saved sessions are **kept** |
| `uninstall.sh --yes --delete-sessions` | Don't ask; delete saved sessions too |
| `uninstall.sh --keep-sessions` | Never touch saved sessions |
| `uninstall.sh --purge-source` | Also delete this source folder |

### First run
1. Pick a source in the toolbar menu: all system audio, one app (e.g. Zoom or Chrome), or a microphone.
2. Press **Record** (⌘R). macOS asks for permission the first time:
   - computer audio: *Screen & System Audio Recording*, audio only
   - microphone: *Microphone*
3. If the translation pack for your languages isn't on the Mac yet, macOS asks to download it.

**Formerly LiveTranslate.** Running `scripts/setup.sh` or `scripts/run.sh` once moves the old app's models, sessions and settings to Kiku's folders (nothing is downloaded again) and removes the old app. macOS asks for microphone / system-audio access again because the app's name changed.

## Languages

Japanese → English is the default. Change it with the language menus in the toolbar (or Settings → Translation), like a translator app: **[spoken language ▾] ⇄ [translate into ▾]**.

- **Spoken languages** are the ones Apple's on-device speech recognition supports on your Mac (about 45: Japanese, English, Chinese, Cantonese, Korean, Spanish, French, German, Italian, Portuguese, Hindi and other Indian languages…). The model downloads the first time you record in a language (marked ↓).
- **Translate into** lists the languages Apple Translation supports. If Apple has no pack for a pair, it's marked *local model only*: the local LLM translates it alone (it handles most major languages).
- **⇄** swaps the two, when the target language can also be recognized as speech.
- Reactions are pulled out onto their own lines for Japanese, English, Chinese, Korean, Spanish, French and German. Other languages are still split into sentences.
- Summaries and session titles are written in the language you translate into. Each recording remembers its languages, so one session can mix them.

See what your Mac offers with `Kiku --list-languages [spoken-locale]`.

## What gets installed where

| What | Where |
|---|---|
| App | `~/Applications/Kiku.app` |
| uv, Python, mlx-lm, LLM weights | `~/Library/Application Support/Kiku/` |
| Build files | `.build/` in this folder |
| Settings | `~/Library/Preferences/com.local.kiku.plist` |
| Logs | `~/Library/Logs/Kiku/` |
| Saved sessions (yours) | `~/Library/Application Support/Kiku/Sessions/` |
| Transcripts from older versions (yours) | `~/Documents/LiveTranslate/` |
| Speech models (one per spoken language used) | managed by macOS; released by the uninstaller |
| Translation packs (one per language pair) | managed by macOS; remove in System Settings → General → Language & Region → Translation Languages |

`uninstall.sh` removes everything in this table except the translation pack (shared with the rest of macOS) and the Command Line Tools. Your saved sessions and old transcripts are only deleted if you say yes when it asks. If you keep them, reinstalling picks them up again.

## Troubleshooting

- **The level meter doesn't move:** check System Settings → Privacy & Security → *Screen & System Audio Recording* (or *Microphone*) and enable Kiku. After a rebuild macOS may ask again, because the app has an ad-hoc signature.
- **"Local model failed":** see `~/Library/Logs/Kiku/llm-server.log`. Running `scripts/setup.sh` again repairs a missing model or environment.
- **Captions lag during fast talk:** when the LLM falls behind, older lines keep their quick Apple translation so the newest line stays current.

## Testing without the UI

Run a recording through the same pipeline (speech-to-text, sentence builder, Apple Translation, and the LLM if the app is open) and print the result with timings. Add `--no-translate` to see only the lines, and `--from en-US --to ja` for other languages. `--test-sentences` runs the sentence builder's built-in checks.

```bash
~/Applications/Kiku.app/Contents/MacOS/Kiku --transcribe-file some-japanese-audio.wav
```

To try the whole app (sessions, summaries) without audio permissions, open it with a recording as its input. It plays the file at 3× speed into a new session (or, with `--continue`, into the latest one) and stops at the end:

```bash
open ~/Applications/Kiku.app --args --demo-session /path/to/japanese.wav
```

## Project layout

```
Package.swift                 Swift package (no dependencies)
Resources/Info.plist          bundle id, privacy texts
Sources/Kiku/
  App.swift                   app, menus and shortcuts, menu bar, command-line flags
  Engine.swift                the pipeline: capture → STT → sentence builder → translation
  Audio/                      Core Audio process tap, microphone, format conversion
  Speech/                     SpeechAnalyzer (any locale), SentenceBuilder (sentences and reactions per language)
  Translation/                Apple Translation, mlx_lm.server process, LLM client, Summarizer
  Model/                      Session (lines, recordings, summary), SessionLibrary (storage), paths
  UI/                         main window (sidebar, conversation, summary), floating overlay, settings
scripts/                      setup.sh, run.sh, uninstall.sh, common.sh (all paths)
```
