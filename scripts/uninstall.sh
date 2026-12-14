#!/bin/bash
# Removes Kiku and everything it created or downloaded, and reports the space freed.
#
#   scripts/uninstall.sh                     # asks before deleting, and asks about your saved sessions
#   scripts/uninstall.sh --yes               # no questions; your saved sessions are KEPT
#   scripts/uninstall.sh --yes --delete-sessions   # no questions; saved sessions deleted too
#   scripts/uninstall.sh --keep-sessions     # never touch saved sessions
#   scripts/uninstall.sh --purge-source      # also delete this source folder
set -uo pipefail
source "$(dirname "$0")/common.sh"

YES=0
DATA_CHOICE=""          # "keep" or "delete"; empty = ask
PURGE_SOURCE=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes) YES=1 ;;
        --keep-sessions) DATA_CHOICE=keep ;;
        --delete-sessions) DATA_CHOICE=delete ;;
        --purge-source) PURGE_SOURCE=1 ;;
        -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
    shift
done

confirm() {
    (( YES )) && return 0
    local answer
    read -r -p "$1 [y/N] " answer
    [[ "$answer" =~ ^[Yy] ]]
}

# Everything in the support folder except the saved sessions (those are asked about separately).
SUPPORT_ITEMS=()
if [[ -d "$SUPPORT_DIR" ]]; then
    while IFS= read -r -d '' item; do SUPPORT_ITEMS+=("$item"); done \
        < <(find "$SUPPORT_DIR" -mindepth 1 -maxdepth 1 ! -name "Sessions" -print0 2>/dev/null)
fi

TARGETS=("$APP_PATH" "$LOG_DIR" "$BUILD_DIR" "$PREFS_FILE" "${OTHER_DIRS[@]}")
(( ${#SUPPORT_ITEMS[@]} )) && TARGETS+=("${SUPPORT_ITEMS[@]}")

# ---------------------------------------------------------------------------
step "Kiku files on this Mac"
TOTAL=0
for p in "${TARGETS[@]}"; do
    [[ -e "$p" ]] || continue
    kb=$(size_kb "$p")
    TOTAL=$(( TOTAL + kb ))
    printf "  %10s  %s\n" "$(human "$kb")" "${p/#$HOME/~}"
done
echo "  Total: $(human "$TOTAL")"

# The user's own data: saved sessions.
DATA_DIRS=()
SESSION_COUNT=0
if [[ -d "$SESSIONS_DIR" ]]; then
    SESSION_COUNT=$(find "$SESSIONS_DIR" -maxdepth 1 -type f -name "*.json" | wc -l | tr -d ' ')
    DATA_DIRS+=("$SESSIONS_DIR")
    step "Your saved data"
    printf "  %10s  %s  (%s sessions: conversations and summaries)\n" \
        "$(human "$(size_kb "$SESSIONS_DIR")")" "${SESSIONS_DIR/#$HOME/~}" "$SESSION_COUNT"
fi
(( TOTAL > 0 || ${#DATA_DIRS[@]} > 0 )) || { ok "Nothing to remove."; exit 0; }

echo
confirm "Remove Kiku (the files listed under \"Kiku files\")?" || { echo "Cancelled."; exit 0; }

# Ask about the user's data before anything is deleted. Unattended runs (--yes) keep it unless told otherwise.
if (( ${#DATA_DIRS[@]} )) && [[ -z "$DATA_CHOICE" ]]; then
    if (( YES )); then
        DATA_CHOICE=keep
    else
        read -r -p "Also delete your saved data ($SESSION_COUNT sessions)? This can't be undone. [y/N] " answer
        [[ "$answer" =~ ^[Yy] ]] && DATA_CHOICE=delete || DATA_CHOICE=keep
    fi
fi

# ---------------------------------------------------------------------------
step "Stopping Kiku"
osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
sleep 1
pkill -f "$APP_BIN" 2>/dev/null || true
pkill -f "$VENV_DIR/bin/python" 2>/dev/null || true
ok "Stopped"

step "Releasing the speech models"
if [[ -x "$APP_BIN" ]]; then
    "$APP_BIN" --release-assets 2>/dev/null || warn "Couldn't release it; macOS will clean it up when no app uses it."
else
    warn "App already gone; skipped (macOS removes unused speech models on its own)."
fi

# Permissions and the Launch Services entry are looked up through the installed app, so do these first.
tccutil reset All "$BUNDLE_ID" >/dev/null 2>&1 && ok "Reset microphone and audio-capture permissions"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -u "$APP_PATH" >/dev/null 2>&1 || true

step "Deleting files"
FREED=0
for p in "${TARGETS[@]}"; do
    [[ -e "$p" ]] || continue
    kb=$(size_kb "$p")
    if rm -rf "$p" 2>/dev/null; then
        FREED=$(( FREED + kb ))
        ok "Removed ${p/#$HOME/~}"
    else
        warn "Couldn't remove ${p/#$HOME/~}"
    fi
done
rmdir "$APPS_DIR" 2>/dev/null || true

defaults delete "$BUNDLE_ID" >/dev/null 2>&1 || true
rm -f "$PREFS_FILE"

KEPT=()
for d in ${DATA_DIRS[@]+"${DATA_DIRS[@]}"}; do
    if [[ "$DATA_CHOICE" == delete ]]; then
        kb=$(size_kb "$d")
        rm -rf "$d" && FREED=$(( FREED + kb )) && ok "Removed ${d/#$HOME/~}"
    else
        KEPT+=("$d")
    fi
done
find "$SUPPORT_DIR" -name ".DS_Store" -maxdepth 1 -delete 2>/dev/null
rmdir "$SUPPORT_DIR" 2>/dev/null && ok "Removed ${SUPPORT_DIR/#$HOME/~} (empty)"

step "Done"
ok "Freed $(human "$FREED")."
if (( ${#KEPT[@]} )); then
    echo "Your saved data was kept:"
    for d in "${KEPT[@]}"; do echo "  • ${d/#$HOME/~}"; done
    echo "Reinstalling with scripts/setup.sh picks the sessions up again. Delete the folder yourself to remove them."
fi
cat <<EOF

Not removed automatically:
  • Apple's translation packs are shared with the rest of macOS.
    Remove them in System Settings → General → Language & Region → Translation Languages.
  • The Xcode Command Line Tools (shared by other software).
EOF

if (( PURGE_SOURCE )); then
    if confirm "Delete the source folder $REPO_DIR too?"; then
        cd "$HOME"
        echo "Removing $REPO_DIR"
        exec rm -rf "$REPO_DIR"
    fi
fi
