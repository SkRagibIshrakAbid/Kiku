#!/bin/bash
# Shared paths and helpers for setup.sh, run.sh and uninstall.sh.
# Every file Kiku creates is listed here. Keep in sync with Sources/Kiku/Model/AppPaths.swift.

APP_NAME="Kiku"
BUNDLE_ID="com.local.kiku"
LEGACY_NAME="LiveTranslate"                 # the app's name before it became Kiku
LEGACY_BUNDLE_ID="com.local.livetranslate"
DEFAULT_MODEL="mlx-community/Qwen3-30B-A3B-Instruct-2507-4bit"
MLX_LM_VERSION="0.32.2"
UV_VERSION="0.13.15"
PYTHON_VERSION="3.12"

[[ -n "${BASH_SOURCE[0]:-}" ]] || { echo "Run these scripts with bash (e.g. scripts/setup.sh), not by sourcing them in zsh." >&2; return 1 2>/dev/null || exit 1; }
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
[[ -f "$REPO_DIR/Package.swift" ]] || { echo "Can't find the Kiku source folder (looked in $REPO_DIR)." >&2; return 1 2>/dev/null || exit 1; }
BUILD_DIR="$REPO_DIR/.build"

APPS_DIR="$HOME/Applications"
APP_PATH="$APPS_DIR/$APP_NAME.app"
APP_BIN="$APP_PATH/Contents/MacOS/$APP_NAME"

SUPPORT_DIR="$HOME/Library/Application Support/$APP_NAME"
BIN_DIR="$SUPPORT_DIR/bin"            # private uv binary
PYTHON_DIR="$SUPPORT_DIR/python"      # uv-managed Python
UV_CACHE="$SUPPORT_DIR/uv-cache"      # uv package cache
VENV_DIR="$SUPPORT_DIR/venv"          # mlx-lm
HF_DIR="$SUPPORT_DIR/hf"              # LLM weights (HF_HOME)

FLUID_DIR="$HOME/Library/Application Support/FluidAudio"   # speaker models from older versions (no longer used)
LOG_DIR="$HOME/Library/Logs/$APP_NAME"
SESSIONS_DIR="$SUPPORT_DIR/Sessions"  # the user's saved sessions (conversations + summaries)
TRANSCRIPTS_DIR="$HOME/Documents/$LEGACY_NAME"   # markdown transcripts written by older versions
PREFS_FILE="$HOME/Library/Preferences/$BUNDLE_ID.plist"
OTHER_DIRS=(
    "$HOME/Library/Caches/$BUNDLE_ID"
    "$HOME/Library/HTTPStorages/$BUNDLE_ID"
    "$HOME/Library/HTTPStorages/$BUNDLE_ID.binarycookies"
    "$HOME/Library/Saved Application State/$BUNDLE_ID.savedState"
    "$HOME/Library/WebKit/$BUNDLE_ID"
    "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || echo /nonexistent/)$BUNDLE_ID"   # Metal shader cache in /var/folders
    "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || echo /nonexistent/)$BUNDLE_ID"
)

# Keep uv and Hugging Face entirely inside SUPPORT_DIR.
export UV_PYTHON_INSTALL_DIR="$PYTHON_DIR"
export UV_CACHE_DIR="$UV_CACHE"
export UV_PYTHON_PREFERENCE="only-managed"
export UV_NO_CONFIG=1
export HF_HOME="$HF_DIR"
export HF_HUB_DISABLE_TELEMETRY=1

if [[ -t 1 ]]; then BOLD=$'\e[1m'; GREEN=$'\e[32m'; RED=$'\e[31m'; YELLOW=$'\e[33m'; RESET=$'\e[0m'
else BOLD=""; GREEN=""; RED=""; YELLOW=""; RESET=""; fi

step() { echo; echo "${BOLD}==> $*${RESET}"; }
ok()   { echo "${GREEN}✓${RESET} $*"; }
warn() { echo "${YELLOW}!${RESET} $*"; }
die()  { echo "${RED}✗ $*${RESET}" >&2; exit 1; }

# Size of a path in KB (0 if missing).
size_kb() { if [[ -e "$1" ]]; then du -sk "$1" 2>/dev/null | awk '{print $1}'; else echo 0; fi; }
human() { awk -v kb="$1" 'BEGIN { if (kb >= 1048576) printf "%.1f GB", kb/1048576; else if (kb >= 1024) printf "%.0f MB", kb/1024; else printf "%d KB", kb }'; }

# Builds the Swift app and assembles ~/Applications/Kiku.app.
build_app() {
    step "Building $APP_NAME (Swift, release)"
    mkdir -p "$LOG_DIR"
    if ! (cd "$REPO_DIR" && swift build -c release --scratch-path "$BUILD_DIR" --cache-path "$BUILD_DIR/cache" \
            > "$LOG_DIR/build.log" 2>&1); then
        grep -E "error:" "$LOG_DIR/build.log" | head -20
        die "Build failed (full log: $LOG_DIR/build.log)"
    fi
    [[ -x "$BUILD_DIR/release/$APP_NAME" ]] || die "Build produced no binary"

    mkdir -p "$APPS_DIR"
    rm -rf "$APP_PATH"
    mkdir -p "$APP_PATH/Contents/MacOS" "$APP_PATH/Contents/Resources"
    # SwiftPM with only the Command Line Tools records SDK 26.0 in the binary, and macOS then treats the app
    # as an older one (for example, Translation reports installed language packs as missing). Record the real SDK.
    vtool -set-build-version macos 26.0 "$(xcrun --show-sdk-version)" -replace \
        -output "$APP_BIN" "$BUILD_DIR/release/$APP_NAME" 2>/dev/null || cp "$BUILD_DIR/release/$APP_NAME" "$APP_BIN"
    cp "$REPO_DIR/Resources/Info.plist" "$APP_PATH/Contents/Info.plist"
    cp "$REPO_DIR/Resources/AppIcon.icns" "$APP_PATH/Contents/Resources/AppIcon.icns"
    # Ad-hoc signature: enough for a personal app and for the privacy prompts.
    codesign --force --sign - --identifier "$BUNDLE_ID" "$APP_PATH" >/dev/null 2>&1 || die "codesign failed"
    ok "App installed at $APP_PATH"
}

# True if any source file is newer than the installed app.
app_is_stale() {
    [[ -x "$APP_BIN" ]] || return 0
    [[ -n "$(find "$REPO_DIR/Sources" "$REPO_DIR/Package.swift" "$REPO_DIR/Resources" -newer "$APP_BIN" -type f 2>/dev/null | head -1)" ]]
}

# The app used to be called LiveTranslate. Moves its models, sessions and settings to Kiku's places (so nothing is
# downloaded again) and removes what's left of the old app. Does nothing once that's done.
migrate_legacy() {
    local old_app="$APPS_DIR/$LEGACY_NAME.app"
    local old_support="$HOME/Library/Application Support/$LEGACY_NAME"
    local old_logs="$HOME/Library/Logs/$LEGACY_NAME"
    local old_prefs="$HOME/Library/Preferences/$LEGACY_BUNDLE_ID.plist"
    local old_other=(
        "$HOME/Library/Caches/$LEGACY_BUNDLE_ID"
        "$HOME/Library/HTTPStorages/$LEGACY_BUNDLE_ID"
        "$HOME/Library/HTTPStorages/$LEGACY_BUNDLE_ID.binarycookies"
        "$HOME/Library/Saved Application State/$LEGACY_BUNDLE_ID.savedState"
        "$HOME/Library/WebKit/$LEGACY_BUNDLE_ID"
        "$(getconf DARWIN_USER_CACHE_DIR 2>/dev/null || echo /nonexistent/)$LEGACY_BUNDLE_ID"
        "$(getconf DARWIN_USER_TEMP_DIR 2>/dev/null || echo /nonexistent/)$LEGACY_BUNDLE_ID"
    )
    local found=0 p
    for p in "$old_app" "$old_support" "$old_logs" "$old_prefs"; do [[ -e "$p" ]] && found=1; done
    defaults read "$LEGACY_BUNDLE_ID" >/dev/null 2>&1 && found=1
    (( found )) || return 0

    step "LiveTranslate is now Kiku: moving your models, sessions and settings"
    osascript -e "tell application id \"$LEGACY_BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    sleep 1
    pkill -f "$old_app/Contents/MacOS/$LEGACY_NAME" 2>/dev/null || true
    pkill -f "$old_support/venv/bin/python" 2>/dev/null || true

    # Let macOS know the old app no longer needs its speech models (Kiku reserves its own on first use).
    [[ -x "$old_app/Contents/MacOS/$LEGACY_NAME" ]] && "$old_app/Contents/MacOS/$LEGACY_NAME" --release-assets >/dev/null 2>&1

    if [[ -d "$old_support" ]]; then
        if [[ ! -e "$SUPPORT_DIR" ]]; then
            mv "$old_support" "$SUPPORT_DIR" || die "Couldn't move $old_support"
            # The Python environment records absolute paths: point them at the new folder.
            local f link
            while IFS= read -r f; do sed -i '' "s|$old_support|$SUPPORT_DIR|g" "$f"; done \
                < <(grep -rlI --fixed-strings "$old_support" "$VENV_DIR" 2>/dev/null)
            while IFS= read -r -d '' f; do
                link="$(readlink "$f")"
                [[ "$link" == "$old_support"* ]] && ln -sfn "$SUPPORT_DIR${link#"$old_support"}" "$f"
            done < <(find "$SUPPORT_DIR" -path "$HF_DIR" -prune -o -type l -print0 2>/dev/null)
            ok "Moved models and sessions to ${SUPPORT_DIR/#$HOME/~}"
        else
            # Both exist: keep Kiku's files, bring over any sessions only the old folder has.
            mkdir -p "$SESSIONS_DIR"
            local moved=0
            for f in "$old_support/Sessions"/*.json; do
                [[ -e "$f" && ! -e "$SESSIONS_DIR/$(basename "$f")" ]] && mv "$f" "$SESSIONS_DIR/" && moved=$((moved + 1))
            done
            (( moved )) && ok "Moved $moved sessions to ${SESSIONS_DIR/#$HOME/~}"
            rm -rf "$old_support"
        fi
    fi

    if defaults read "$LEGACY_BUNDLE_ID" >/dev/null 2>&1; then
        if ! defaults read "$BUNDLE_ID" >/dev/null 2>&1; then
            defaults export "$LEGACY_BUNDLE_ID" - | sed 's/LiveTranslateOverlay/KikuOverlay/' | defaults import "$BUNDLE_ID" - \
                && ok "Kept your settings"
        fi
        defaults delete "$LEGACY_BUNDLE_ID" >/dev/null 2>&1 || true
    fi
    rm -f "$old_prefs"

    tccutil reset All "$LEGACY_BUNDLE_ID" >/dev/null 2>&1 || true
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$old_app" >/dev/null 2>&1 || true
    rm -rf "$old_app" "$old_logs" "${old_other[@]}"
    rm -rf "$BUILD_DIR"/*/release/"$LEGACY_NAME"* "$BUILD_DIR"/release/"$LEGACY_NAME"* 2>/dev/null
    ok "Removed the old LiveTranslate app"
    warn "macOS will ask again for microphone / system-audio access, because the app has a new name."
}
