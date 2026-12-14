#!/bin/bash
# Installs Kiku's local translation model: a private Python with mlx-lm, and the model weights.
# Used by the app (Settings → Translation, and the first-launch setup) and by scripts/setup.sh.
# Everything goes into ~/Library/Application Support/Kiku (or $KIKU_SUPPORT_DIR). Safe to run again:
# finished steps are skipped, and an interrupted model download keeps the files it finished (the default model
# comes in 4 parts of up to 5.4 GB; a part that was cut off starts again).
#
#   install-model.sh [--model <hugging-face-id>]
#
# Besides readable messages it prints lines the app reads:
#   STEP python | STEP packages | STEP model     a step starts
#   TOTAL <bytes>                                 size of the model download
#   DONE                                          everything is installed
#   ERROR <message>                               it failed (exit code is non-zero too)
set -uo pipefail

MODEL="mlx-community/Qwen3-30B-A3B-Instruct-2507-4bit"
MLX_LM_VERSION="0.32.2"
UV_VERSION="0.13.15"
PYTHON_VERSION="3.12"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --model) MODEL="${2:?--model needs a Hugging Face model id}"; shift 2 ;;
        *) echo "ERROR Unknown option: $1"; exit 2 ;;
    esac
done

SUPPORT_DIR="${KIKU_SUPPORT_DIR:-$HOME/Library/Application Support/Kiku}"
BIN_DIR="$SUPPORT_DIR/bin"
VENV_DIR="$SUPPORT_DIR/venv"
export UV_PYTHON_INSTALL_DIR="$SUPPORT_DIR/python"
export UV_CACHE_DIR="$SUPPORT_DIR/uv-cache"
export UV_PYTHON_PREFERENCE="only-managed"
export UV_NO_CONFIG=1
export HF_HOME="$SUPPORT_DIR/hf"
export HF_HUB_DISABLE_TELEMETRY=1
export HF_HUB_DISABLE_XET=1   # plain HTTP writes files as they arrive, so the app can show progress

fail() { echo "ERROR $*"; exit 1; }
# Long steps run in the background so a SIGTERM (Cancel in the app) stops them right away, children included.
CHILD=""
trap '[[ -n "$CHILD" ]] && pkill -TERM -P "$CHILD" 2>/dev/null; [[ -n "$CHILD" ]] && kill -TERM "$CHILD" 2>/dev/null; exit 143' TERM INT
run() { "$@" & CHILD=$!; wait "$CHILD"; local status=$?; CHILD=""; return $status; }
[[ "$(uname -m)" == "arm64" ]] || fail "The local model needs an Apple Silicon Mac."
mkdir -p "$SUPPORT_DIR" || fail "Can't create $SUPPORT_DIR"

# --- Python -----------------------------------------------------------------
echo "STEP python"
if [[ ! -x "$BIN_DIR/uv" ]]; then
    TMP="$(mktemp -d)"
    trap 'rm -rf "$TMP"' EXIT
    URL="https://github.com/astral-sh/uv/releases/download/$UV_VERSION/uv-aarch64-apple-darwin.tar.gz"
    curl -fsSL "$URL" -o "$TMP/uv.tar.gz" || fail "Couldn't download uv. Check the internet connection."
    curl -fsSL "$URL.sha256" -o "$TMP/uv.sha256" || fail "Couldn't download uv's checksum."
    [[ "$(awk '{print $1}' "$TMP/uv.sha256")" == "$(shasum -a 256 "$TMP/uv.tar.gz" | awk '{print $1}')" ]] \
        || fail "uv's checksum doesn't match; the download may be damaged."
    mkdir -p "$BIN_DIR"
    tar -xzf "$TMP/uv.tar.gz" -C "$TMP" && cp "$TMP/uv-aarch64-apple-darwin/uv" "$BIN_DIR/uv" && chmod +x "$BIN_DIR/uv" \
        || fail "Couldn't unpack uv."
fi
if [[ ! -x "$VENV_DIR/bin/python" ]]; then
    "$BIN_DIR/uv" venv --quiet --python "$PYTHON_VERSION" "$VENV_DIR" || fail "Couldn't set up Python."
fi
echo "Python $("$VENV_DIR/bin/python" -c 'import platform; print(platform.python_version())')"

# --- mlx-lm -----------------------------------------------------------------
echo "STEP packages"
if ! "$VENV_DIR/bin/python" -c "import mlx_lm, sys; sys.exit(0 if mlx_lm.__version__ == '$MLX_LM_VERSION' else 1)" 2>/dev/null; then
    run "$BIN_DIR/uv" pip install --quiet --python "$VENV_DIR/bin/python" "mlx-lm==$MLX_LM_VERSION" \
        || fail "Couldn't install mlx-lm. Check the internet connection."
fi
"$BIN_DIR/uv" cache clean --quiet 2>/dev/null || true   # the download cache isn't needed after install
echo "mlx-lm $MLX_LM_VERSION"

# --- Model weights ----------------------------------------------------------
echo "STEP model"
cat > "$SUPPORT_DIR/.download-model.py" <<'PY'
import os, sys, glob
from huggingface_hub import HfApi, snapshot_download
repo = sys.argv[1]
blobs = os.path.join(os.environ["HF_HOME"], "hub", "models--" + repo.replace("/", "--"), "blobs")
def clean_partials():
    # Each attempt writes its own *.incomplete file, so a cut-off part can't be continued: remove old ones.
    for f in glob.glob(os.path.join(blobs, "*.incomplete")):
        os.remove(f)
clean_partials()
try:
    info = HfApi().model_info(repo, files_metadata=True)
    print("TOTAL", sum(s.size or 0 for s in info.siblings), flush=True)
except Exception as e:  # offline and already downloaded is fine; snapshot_download decides
    print("Couldn't read the model size:", e, flush=True)
path = snapshot_download(repo_id=repo)
clean_partials()
print("Model saved to", path, flush=True)
PY
run "$VENV_DIR/bin/python" "$SUPPORT_DIR/.download-model.py" "$MODEL" || fail "The model download stopped. Try again to resume it."
rm -f "$SUPPORT_DIR/.download-model.py"
echo "DONE"
