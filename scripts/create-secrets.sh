#!/usr/bin/env bash
# Create the Kubernetes Secrets the stack needs. Nothing secret is stored in git.
# Usage:
#   DISCORD_BOT_TOKEN=... DISCORD_ALLOWED_USERS=123456789012345678 scripts/create-secrets.sh
#
# DISCORD_ALLOWED_USERS is YOUR numeric Discord user ID (Settings > Advanced >
# Developer Mode, then right-click your name > Copy User ID). It is NOT the
# application ID. Comma-separate several IDs.
set -euo pipefail
NS=ai

: "${DISCORD_BOT_TOKEN:?set DISCORD_BOT_TOKEN}"
: "${DISCORD_ALLOWED_USERS:?set DISCORD_ALLOWED_USERS (your numeric Discord user ID)}"

create() {  # create-or-replace without printing values
  kubectl -n "$NS" create secret generic "$@" --dry-run=client -o yaml | kubectl apply -f -
}

# Postgres password: hex only, so it is safe inside the DB connection URL.
if ! kubectl -n "$NS" get secret honcho-db >/dev/null 2>&1; then
  create honcho-db --from-literal=POSTGRES_PASSWORD="$(openssl rand -hex 24)"
else
  echo "honcho-db exists; keeping it (changing it would lock Honcho out of Postgres)"
fi

if ! kubectl -n "$NS" get secret hermes-api >/dev/null 2>&1; then
  create hermes-api --from-literal=API_SERVER_KEY="$(openssl rand -hex 32)"
fi

create hermes-discord \
  --from-literal=DISCORD_BOT_TOKEN="$DISCORD_BOT_TOKEN" \
  --from-literal=DISCORD_ALLOWED_USERS="$DISCORD_ALLOWED_USERS"

kubectl -n "$NS" get secrets
