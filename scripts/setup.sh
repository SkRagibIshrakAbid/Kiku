#!/bin/bash
# Sets up Kiku on this Mac: private Python + mlx-lm, the LLM weights, the app, and the speech models.
# Safe to run again: finished steps are skipped.
#
#   scripts/setup.sh                 # everything, default model
#   scripts/setup.sh --model <id>    # use another mlx-community model from Hugging Face
#   scripts/setup.sh --no-llm        # skip the LLM (Apple translation only, ~17 GB less)
#   scripts/setup.sh --rebuild       # force rebuilding the app
set -euo pipefail
source "$(dirname "$0")/common.sh"

MODEL=""
REBUILD=0
NO_LLM=0
while [[ $# -gt 0 ]]; do
    case "$1" in
        --model) MODEL="${2:?--model needs a Hugging Face model id}"; shift 2 ;;
        --rebuild) REBUILD=1; shift ;;
        --no-llm) NO_LLM=1; shift ;;
        -h|--help) sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "Unknown option: $1 (see --help)" ;;
    esac
done
if [[ -z "$MODEL" ]]; then
    MODEL="$(defaults read "$BUNDLE_ID" llmModel 2>/dev/null || echo "$DEFAULT_MODEL")"
fi

# ---------------------------------------------------------------------------
step "Checking this Mac"
[[ "$(uname -m)" == "arm64" ]] || die "Kiku needs an Apple Silicon Mac."
MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
(( MACOS_MAJOR >= 26 )) || die "Kiku needs macOS 26 or newer (this Mac has $(sw_vers -productVersion))."
ok "macOS $(sw_vers -productVersion), $(sysctl -n machdep.cpu.brand_string), $(( $(sysctl -n hw.memsize) / 1073741824 )) GB RAM"

if ! xcode-select -p >/dev/null 2>&1 || ! command -v swift >/dev/null 2>&1; then
    xcode-select --install 2>/dev/null || true
    die "The Xcode Command Line Tools are needed. Finish the install window that just opened, then run this script again."
fi
ok "$(swift --version 2>/dev/null | head -1)"

NEED_GB=$(( NO_LLM ? 4 : 25 ))
FREE_GB="$(df -g "$HOME" | awk 'NR==2 {print $4}')"
(( FREE_GB >= NEED_GB )) || die "Need about $NEED_GB GB free; only $FREE_GB GB available."
ok "$FREE_GB GB free"

mkdir -p "$SUPPORT_DIR" "$LOG_DIR"

# ---------------------------------------------------------------------------
if (( NO_LLM )); then
    defaults write "$BUNDLE_ID" llmEnabled -bool false
    warn "Skipping the LLM: translations will come from Apple Translation only."
else
    step "Local model: $MODEL"
    echo "This is a large download the first time (the default model is about 17 GB). If it's interrupted, finished files are kept."
    "$REPO_DIR/Resources/install-model.sh" --model "$MODEL" | while IFS= read -r line; do
        case "$line" in
            "STEP python") echo "• Private Python (in ${SUPPORT_DIR/#$HOME/~})" ;;
            "STEP packages") echo "• mlx-lm" ;;
            "STEP model") echo "• Model weights" ;;
            TOTAL\ *) echo "  Model size: $(human $(( ${line#TOTAL } / 1024 ))) (files already downloaded are skipped)" ;;
            DONE) ;;
            ERROR\ *) echo "${RED}✗ ${line#ERROR }${RESET}" >&2 ;;
            *) echo "  $line" ;;
        esac
    done
    (( PIPESTATUS[0] == 0 )) || die "Setting up the local model failed. Run setup.sh again to resume."
    defaults write "$BUNDLE_ID" llmModel "$MODEL"
    defaults write "$BUNDLE_ID" llmEnabled -bool true
    ok "Model ready"
fi

# ---------------------------------------------------------------------------
if (( REBUILD )) || app_is_stale; then
    build_app
else
    step "App"
    ok "Up to date at $APP_PATH"
fi

# ---------------------------------------------------------------------------
step "Speech model"
"$APP_BIN" --prepare || warn "Some models couldn't be prepared now; the app will try again when you press Start."

# ---------------------------------------------------------------------------
step "Done"
TOTAL=0
for p in "$APP_PATH" "$SUPPORT_DIR" "$BUILD_DIR"; do TOTAL=$(( TOTAL + $(size_kb "$p") )); done
ok "Kiku uses $(human "$TOTAL") on disk (app, Python + LLM, build files)."
cat <<EOF

Start it with:  scripts/run.sh   (or open ~/Applications/Kiku.app)

On first use macOS will ask for:
  • System audio: "Screen & System Audio Recording" (audio only) when you pick computer audio
  • Microphone: when you pick a microphone
Remove everything later with:  scripts/uninstall.sh
EOF
