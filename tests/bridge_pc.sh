#!/bin/bash
# Runs a command with the real Windows backend and a real cloud server at its side.
# RESTOREAI_BRIDGE tells the command the port and token of the PC, RESTOREAI_CLOUD the port of the cloud and of the door to its code.
# Usage: PYTHON=.venv/bin/python bash tests/bridge_pc.sh command [arguments]
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
python=${PYTHON:-python3}
data=$(mktemp -d)
mkfifo "$data/ready" "$data/open"
mkdir "$data/cloud"
read -r port door < <("$python" -c 'import socket; s=[socket.socket() for _ in "ab"]; [x.bind(("",0)) for x in s]; print(*[x.getsockname()[1] for x in s])')
echo "{\"name\": \"Test cloud\", \"address\": \"127.0.0.1\", \"port\": $port, \"price_per_hour\": 1, \"currency\": \"USD\"}" > "$data/cloud/cloud.json"
(cd "$root" && RESTOREAI_DATA="$data" exec "$python" -m windows_engine.api.server) > "$data/ready" &
pids=($!)
(cd "$root" && RESTOREAI_DATA="$data/cloud" exec "$python" -m cloud.job_service run) > "$data/open" &
pids+=($!)
(cd "$root" && PYTHONPATH="$root" RESTOREAI_DATA="$data/cloud" exec "$python" tests/cloud_door.py "$door") &
pids+=($!)
trap 'kill "${pids[@]}" 2>/dev/null || true; wait "${pids[@]}" 2>/dev/null || true; rm -rf "$data"' EXIT
read -r line < "$data/ready"
read -r _ < "$data/open"
RESTOREAI_BRIDGE=$(sed -E 's/.*"port": ([0-9]+), "token": "([^"]+)".*/\1 \2/' <<< "$line")
export RESTOREAI_BRIDGE RESTOREAI_CLOUD="$port $door"
"$@"
