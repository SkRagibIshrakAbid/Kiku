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
migrate_legacy   # before reading settings, so a model chosen under the old name is kept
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
    step "Private Python environment for the LLM (in $SUPPORT_DIR)"
    if [[ ! -x "$BIN_DIR/uv" ]]; then
        TMP="$(mktemp -d)"
        trap 'rm -rf "$TMP"' EXIT
        URL="https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz"
        curl -fsSL "$URL" -o "$TMP/uv.tar.gz" || die "Couldn't download uv"
        curl -fsSL "$URL.sha256" -o "$TMP/uv.sha256" || die "Couldn't download uv checksum"
        EXPECTED="$(awk '{print $1}' "$TMP/uv.sha256")"
        ACTUAL="$(shasum -a 256 "$TMP/uv.tar.gz" | awk '{print $1}')"
        [[ "$EXPECTED" == "$ACTUAL" ]] || die "uv checksum mismatch"
        mkdir -p "$BIN_DIR"
        tar -xzf "$TMP/uv.tar.gz" -C "$TMP"
        cp "$TMP/uv-aarch64-apple-darwin/uv" "$BIN_DIR/uv"
        chmod +x "$BIN_DIR/uv"
    fi
    ok "uv $("$BIN_DIR/uv" --version | awk '{print $2}')"

    if [[ ! -x "$VENV_DIR/bin/python" ]]; then
        "$BIN_DIR/uv" venv --quiet --python "$PYTHON_VERSION" "$VENV_DIR"
    fi
    if ! "$VENV_DIR/bin/python" -c "import mlx_lm, sys; sys.exit(0 if mlx_lm.__version__ == '$MLX_LM_VERSION' else 1)" 2>/dev/null; then
        "$BIN_DIR/uv" pip install --quiet --python "$VENV_DIR/bin/python" "mlx-lm==$MLX_LM_VERSION"
    fi
    "$BIN_DIR/uv" cache clean --quiet 2>/dev/null || true   # the download cache isn't needed after install
    ok "Python $("$VENV_DIR/bin/python" -c 'import platform; print(platform.python_version())'), mlx-lm $MLX_LM_VERSION"

    step "LLM weights: $MODEL"
    echo "This is a large download the first time (the default model is about 17 GB). It resumes if interrupted."
    "$VENV_DIR/bin/python" - "$MODEL" <<'PY' || die "Model download failed. Run setup.sh again to resume."
import sys
from huggingface_hub import snapshot_download
path = snapshot_download(repo_id=sys.argv[1])
print("saved to", path)
PY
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
# Older versions detected speakers with FluidAudio models; they're no longer used.
for d in "$FLUID_DIR/Models/sortformer" "$FLUID_DIR/Models/ls-eend"; do
    if [[ -d "$d" ]]; then
        kb=$(size_kb "$d"); rm -rf "$d" && ok "Removed unused speaker model ${d/#$HOME/~} ($(human "$kb"))"
    fi
done
rmdir "$FLUID_DIR/Models" "$FLUID_DIR" 2>/dev/null || true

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
