#!/usr/bin/env bash
# Converts the lab's Secrets into SealedSecrets under manifests/secrets/ (step 5.2).
# The output is encrypted with this cluster's public key and is safe to commit;
# only the controller in this cluster can decrypt it.
#
# Safe to re-run (for example after creating the agent key in step 7).
# Needs: kubeseal, jq, and the sealed-secrets controller running in kube-system.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
out_dir="$root/manifests/secrets"
mkdir -p "$out_dir"

targets=(
  "ai-gateway/litellm-masterkey"
  "ai-gateway/litellm-db"
  "ai-gateway/litellm-env"
  "ai-apps/agent-litellm-key"     # only exists after step 7
)

for t in "${targets[@]}"; do
  ns="${t%%/*}"; name="${t#*/}"
  if ! kubectl -n "$ns" get secret "$name" >/dev/null 2>&1; then
    echo "skip   $t (does not exist yet)"
    continue
  fi

  # Seal only name, namespace, type and data - not cluster-generated metadata
  kubectl -n "$ns" get secret "$name" -o json \
    | jq '{apiVersion, kind, type, data, metadata: {name: .metadata.name, namespace: .metadata.namespace}}' \
    | kubeseal --format yaml > "$out_dir/$ns-$name.yaml"

  # Let the controller take over the Secret that already exists instead of
  # refusing to overwrite it
  kubectl -n "$ns" annotate secret "$name" sealedsecrets.bitnami.com/managed=true --overwrite >/dev/null
  echo "sealed $t -> manifests/secrets/$ns-$name.yaml"
done

echo
echo "Next: git add manifests/secrets && git commit -m 'Seal secrets' && git push"
