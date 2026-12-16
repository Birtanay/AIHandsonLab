#!/usr/bin/env bash
# Creates the lab's virtual keys through the LiteLLM admin API.
#
#   ./scripts/create-keys.sh           two "team" keys (step 4), saved to .local/keys.env
#   ./scripts/create-keys.sh --agent   one key for the agent, stored as Secret ai-apps/agent-litellm-key (step 7)
#
# Needs the gateway on localhost:4000, e.g. in another terminal:
#   kubectl -n ai-gateway port-forward svc/litellm 4000:4000
set -euo pipefail

base_url="${LITELLM_URL:-http://localhost:4000}"
root="$(cd "$(dirname "$0")/.." && pwd)"
master_key="$("$root/scripts/get-master-key.sh")"

new_key() {
  curl -sS --fail-with-body "$base_url/key/generate" \
    -H "Authorization: Bearer $master_key" \
    -H "Content-Type: application/json" \
    -d "$1" | jq -r '.key'
}

if [ "${1:-}" = "--agent" ]; then
  key="$(new_key '{
    "key_alias": "agent-k8s-reader",
    "models": ["local-small"],
    "max_budget": 0.05,
    "budget_duration": "1d",
    "rpm_limit": 30,
    "metadata": {"owner": "ai-apps/agent"}
  }')"
  kubectl -n ai-apps create secret generic agent-litellm-key --from-literal=api-key="$key" \
    --dry-run=client -o yaml | kubectl apply -f -
  echo "Agent key created and stored in Secret ai-apps/agent-litellm-key"
  exit 0
fi

# Team A: generous. Team B: deliberately tight so you can watch the limits trigger.
team_a="$(new_key '{
  "key_alias": "team-a",
  "models": ["local-small", "local-tiny"],
  "max_budget": 1.00,
  "budget_duration": "30d",
  "rpm_limit": 60,
  "metadata": {"team": "team-a"}
}')"
team_b="$(new_key '{
  "key_alias": "team-b",
  "models": ["local-tiny"],
  "max_budget": 0.0005,
  "budget_duration": "1d",
  "rpm_limit": 3,
  "metadata": {"team": "team-b"}
}')"

# .local/ is in .gitignore
mkdir -p "$root/.local"
umask 077
cat > "$root/.local/keys.env" <<EOF
export TEAM_A_KEY='$team_a'
export TEAM_B_KEY='$team_b'
EOF
echo "Keys written to .local/keys.env. Load them into this terminal with:"
echo "  source .local/keys.env"
