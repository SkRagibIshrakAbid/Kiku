#!/bin/bash
# Starts Kiku, rebuilding it first if the source code changed.
set -euo pipefail
source "$(dirname "$0")/common.sh"
migrate_legacy

if [[ ! -x "$VENV_DIR/bin/python" && "$(defaults read "$BUNDLE_ID" llmEnabled 2>/dev/null || echo 1)" == "1" ]]; then
    warn "The LLM isn't installed yet. Run scripts/setup.sh first (or scripts/setup.sh --no-llm)."
fi
if app_is_stale; then
    build_app
fi
open "$APP_PATH"
ok "Kiku is running. Logs: $LOG_DIR"
