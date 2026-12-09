#!/bin/bash
# Verify llama-swap's published LAN port after deployment. Authentication and
# aliases live in operator-owned config, so Compose alone cannot guarantee that
# the port rejects keyless requests or that Open WebUI's models exist.

set -euo pipefail

CONFIG_DIR="${CONFIG_DIR:?CONFIG_DIR not set}"
ENV_FILE="${ENV_FILE:?ENV_FILE not set}"
REPO_ROOT="$(cd "$(dirname "$0")/../.." && pwd)"

source "$REPO_ROOT/scripts/lib.sh"

set -a
# shellcheck disable=SC1090,SC1091
[ -f "$CONFIG_DIR/common.env" ] && . "$CONFIG_DIR/common.env"
# shellcheck disable=SC1090
. "$ENV_FILE"
set +a

validate_env LLAMA_SWAP_HTTP_PORT LLAMA_SWAP_API_KEY

for command in curl jq; do
    if ! command -v "$command" &> /dev/null; then
        echo "  ERROR: $command not found — ai post-up needs it to verify llama-swap." >&2
        exit 1
    fi
done

LLAMA_SWAP_URL="http://127.0.0.1:${LLAMA_SWAP_HTTP_PORT}"
MODELS_FILE=$(mktemp)
trap 'rm -f "$MODELS_FILE"' EXIT

echo "  post-up: waiting for llama-swap ..."
deadline=$(( $(date +%s) + 180 ))
until curl --fail --silent --show-error "$LLAMA_SWAP_URL/health" > /dev/null; do
    if [ "$(date +%s)" -ge "$deadline" ]; then
        echo "  ERROR: llama-swap did not become healthy within the wait window." >&2
        exit 1
    fi
    sleep 5
done

status=$(curl --silent --show-error \
    --output /dev/null \
    --write-out '%{http_code}' \
    "$LLAMA_SWAP_URL/v1/models")
if [ "$status" != "401" ]; then
    echo "  ERROR: llama-swap answered a request without an API key with HTTP $status." >&2
    echo "         List \"\${env.CLIENT_API_KEY}\" under apiKeys in" >&2
    echo "         $CONFIG_DIR/llama-swap/config.yml." >&2
    exit 1
fi

status=$(curl --silent --show-error \
    --output "$MODELS_FILE" \
    --write-out '%{http_code}' \
    --header "Authorization: Bearer $LLAMA_SWAP_API_KEY" \
    "$LLAMA_SWAP_URL/v1/models")
if [ "$status" != "200" ]; then
    echo "  ERROR: llama-swap rejected LLAMA_SWAP_API_KEY with HTTP $status." >&2
    exit 1
fi

# Open WebUI silently uses the chat model when its task model is not listed.
for model in "${OPEN_WEBUI_TASK_MODEL_EXTERNAL:-}" "${OPEN_WEBUI_RAG_EMBEDDING_MODEL:-}"; do
    [ -n "$model" ] || continue
    if ! jq --exit-status --arg id "$model" 'any(.data[]; .id == $id)' \
            "$MODELS_FILE" > /dev/null; then
        echo "  ERROR: llama-swap does not list Open WebUI model '$model'." >&2
        echo "         Define it as an alias and set includeAliasesInList: true." >&2
        exit 1
    fi
done

echo "  post-up: llama-swap requires its API key and lists Open WebUI's models"
