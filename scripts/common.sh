#!/bin/bash
# Shared paths and helpers for setup.sh, run.sh and uninstall.sh.
# Every file Kiku creates is listed here. Keep in sync with Sources/Kiku/Model/AppPaths.swift.

APP_NAME="Kiku"
BUNDLE_ID="com.local.kiku"
DEFAULT_MODEL="mlx-community/Qwen3-30B-A3B-Instruct-2507-4bit"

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

LOG_DIR="$HOME/Library/Logs/$APP_NAME"
SESSIONS_DIR="$SUPPORT_DIR/Sessions"  # the user's saved sessions (conversations + summaries)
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

# Builds the Swift app and assembles Kiku.app in $1 (default ~/Applications).
build_app() {
    local apps_dir="${1:-$APPS_DIR}"
    local app_path="$apps_dir/$APP_NAME.app"
    local app_bin="$app_path/Contents/MacOS/$APP_NAME"
    step "Building $APP_NAME (Swift, release)"
    mkdir -p "$LOG_DIR"
    if ! (cd "$REPO_DIR" && swift build -c release --scratch-path "$BUILD_DIR" --cache-path "$BUILD_DIR/cache" \
            > "$LOG_DIR/build.log" 2>&1); then
        grep -E "error:" "$LOG_DIR/build.log" | head -20
        die "Build failed (full log: $LOG_DIR/build.log)"
    fi
    [[ -x "$BUILD_DIR/release/$APP_NAME" ]] || die "Build produced no binary"

    mkdir -p "$apps_dir"
    rm -rf "$app_path"
    mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
    # SwiftPM with only the Command Line Tools records SDK 26.0 in the binary, and macOS then treats the app
    # as an older one (for example, Translation reports installed language packs as missing). Record the real SDK.
    vtool -set-build-version macos 26.0 "$(xcrun --show-sdk-version)" -replace \
        -output "$app_bin" "$BUILD_DIR/release/$APP_NAME" 2>/dev/null || cp "$BUILD_DIR/release/$APP_NAME" "$app_bin"
    cp "$REPO_DIR/Resources/Info.plist" "$app_path/Contents/Info.plist"
    cp "$REPO_DIR/Resources/AppIcon.icns" "$app_path/Contents/Resources/AppIcon.icns"
    cp "$REPO_DIR/Resources/install-model.sh" "$app_path/Contents/Resources/install-model.sh"
    # Ad-hoc signature: enough for a personal app and for the privacy prompts.
    codesign --force --sign - --identifier "$BUNDLE_ID" "$app_path" >/dev/null 2>&1 || die "codesign failed"
    ok "App built at $app_path"
}

# True if any source file is newer than the installed app.
app_is_stale() {
    [[ -x "$APP_BIN" ]] || return 0
    [[ -n "$(find "$REPO_DIR/Sources" "$REPO_DIR/Package.swift" "$REPO_DIR/Resources" -newer "$APP_BIN" -type f 2>/dev/null | head -1)" ]]
}

