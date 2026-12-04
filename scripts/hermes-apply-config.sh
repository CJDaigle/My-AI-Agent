#!/usr/bin/env bash
# Push honcho.json and apply this stack's settings to Hermes' config.yaml,
# then restart Hermes. Runs everything as the unprivileged "hermes" user.
# Usage: scripts/hermes-apply-config.sh [path/to/honcho.json]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
HONCHO_JSON="${1:-$ROOT/config/hermes/honcho.json}"
NS=ai

if [[ ! -f "$HONCHO_JSON" ]]; then
  echo "Missing $HONCHO_JSON - copy config/hermes/honcho.json.example to honcho.json and set peerName." >&2
  exit 1
fi

as_hermes() { kubectl -n "$NS" exec -i deploy/hermes -- su -s /bin/sh hermes -c "$1"; }

as_hermes 'cat > /opt/data/honcho.json' < "$HONCHO_JSON"
as_hermes '/opt/hermes/.venv/bin/python -' < "$ROOT/config/hermes/apply_config.py"

kubectl -n "$NS" rollout restart deploy/hermes
kubectl -n "$NS" rollout status deploy/hermes
