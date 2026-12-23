#!/bin/bash
# Runs a command with the real Windows backend at its side. RESTOREAI_BRIDGE tells the command its port and token.
# Usage: PYTHON=.venv/bin/python bash tests/bridge_pc.sh command [arguments]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
data=$(mktemp -d)
mkfifo "$data/ready"
(cd "$root" && RESTOREAI_DATA="$data" exec "${PYTHON:-python3}" -m windows_engine.api.server) > "$data/ready" &
pc=$!
trap 'kill $pc 2>/dev/null || true; wait $pc 2>/dev/null || true; rm -rf "$data"' EXIT
read -r line < "$data/ready"
RESTOREAI_BRIDGE=$(sed -E 's/.*"port": ([0-9]+), "token": "([^"]+)".*/\1 \2/' <<< "$line")
export RESTOREAI_BRIDGE
"$@"
