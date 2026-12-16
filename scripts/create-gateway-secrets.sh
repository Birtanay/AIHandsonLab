#!/usr/bin/env bash
# Creates the Secrets the gateway needs (step 4). Values are generated here and
# go straight into the cluster - never to disk or Git. In step 5 the same
# Secrets are converted to SealedSecrets.
#
#   ./scripts/create-gateway-secrets.sh               master key + database password
#   ./scripts/create-gateway-secrets.sh --lmstudio    also asks for the LM Studio API token
#   ./scripts/create-gateway-secrets.sh --anthropic   also asks for an Anthropic API key
#
# Tokens are read with a hidden prompt so they do not land in your shell history.
set -euo pipefail
ns=ai-gateway

want_lmstudio=false
want_anthropic=false
for arg in "$@"; do
  case "$arg" in
    --lmstudio)  want_lmstudio=true ;;
    --anthropic) want_anthropic=true ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

exists() { kubectl -n "$ns" get secret "$1" >/dev/null 2>&1; }

if exists litellm-masterkey; then
  echo "litellm-masterkey already exists - left unchanged"
else
  kubectl -n "$ns" create secret generic litellm-masterkey \
    --from-literal=masterkey="sk-$(openssl rand -hex 24)"
fi

if exists litellm-db; then
  echo "litellm-db already exists - left unchanged"
else
  # Hex only, so the password is safe inside the postgresql:// URL
  kubectl -n "$ns" create secret generic litellm-db \
    --from-literal=username=litellm \
    --from-literal=password="$(openssl rand -hex 24)"
fi

# litellm-env holds provider credentials. Keep any values already in it.
current_env() {
  { kubectl -n "$ns" get secret litellm-env -o json 2>/dev/null \
      | jq -r --arg k "$1" '.data[$k] // empty' \
      | base64 --decode 2>/dev/null; } || true
}
lm_token="$(current_env LM_STUDIO_API_KEY)"
anthropic_key="$(current_env ANTHROPIC_API_KEY)"

if $want_lmstudio; then
  read -r -s -p "LM Studio API token: " lm_token; echo
fi
if $want_anthropic; then
  read -r -s -p "Anthropic API key: " anthropic_key; echo
fi

# LiteLLM needs *some* value for the LM Studio key even when LM Studio has
# authentication switched off; LM Studio then ignores it.
: "${lm_token:=lm-studio-auth-off}"

args=(--from-literal=LM_STUDIO_API_KEY="$lm_token")
if [ -n "$anthropic_key" ]; then
  args+=(--from-literal=ANTHROPIC_API_KEY="$anthropic_key")
fi

kubectl -n "$ns" create secret generic litellm-env "${args[@]}" \
  --dry-run=client -o yaml | kubectl apply -f -

echo
echo "Done. If the gateway is already running, restart it to pick up changes:"
echo "  kubectl -n $ns rollout restart deploy/litellm"
