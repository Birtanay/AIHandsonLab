#!/usr/bin/env bash
# Prints the LiteLLM master (admin) key from the cluster.
#
#   export LITELLM_MASTER_KEY="$(./scripts/get-master-key.sh)"
set -euo pipefail
kubectl -n ai-gateway get secret litellm-masterkey -o jsonpath='{.data.masterkey}' | base64 --decode
