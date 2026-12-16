#!/usr/bin/env bash
# Sends one of the request bodies in tests/ to the gateway.
#
#   ./scripts/call.sh <key> <tests/file.json>            pretty-printed JSON response
#   ./scripts/call.sh <key> <tests/file.json> --status   HTTP status code only
#   ./scripts/call.sh -     <tests/file.json> --status   no key at all
#
# Gateway address: $LITELLM_URL, default http://localhost:4000 (the port-forward).
# Example:  ./scripts/call.sh "$TEAM_A_KEY" tests/chat-local.json
set -euo pipefail

key="${1:?usage: $0 <key|-> <body.json> [--status]}"
body="${2:?usage: $0 <key|-> <body.json> [--status]}"
url="${LITELLM_URL:-http://localhost:4000}/v1/chat/completions"
# -k only matters for the https ingress in step 5.3 (the Mac does not trust the lab CA)
curl_opts=(-sS -k "$url" -H "Content-Type: application/json" -d "@$body")
if [ "$key" != "-" ]; then
  curl_opts+=(-H "Authorization: Bearer $key")
fi

if [ "${3:-}" = "--status" ]; then
  curl "${curl_opts[@]}" -o /dev/null -w '%{http_code}\n'
elif grep -q '"stream": *true' "$body"; then
  curl -N "${curl_opts[@]}"          # stream: print chunks as they arrive
else
  curl "${curl_opts[@]}" | jq .
fi
