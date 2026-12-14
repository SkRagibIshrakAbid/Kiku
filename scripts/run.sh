#!/bin/bash
# Starts Kiku, rebuilding it first if the source code changed.
set -euo pipefail
source "$(dirname "$0")/common.sh"

if [[ ! -x "$VENV_DIR/bin/python" && "$(defaults read "$BUNDLE_ID" llmEnabled 2>/dev/null || echo 1)" == "1" ]]; then
    warn "The local model isn't installed yet: Kiku offers to download it, or run scripts/setup.sh."
fi
if app_is_stale; then
    build_app
fi
open "$APP_PATH"
ok "Kiku is running. Logs: $LOG_DIR"
