#!/usr/bin/env bash
# "Turns on" one or more lab components the GitOps way: moves their Argo CD
# Application files from apps-staged/ to apps/, commits, pushes, and asks Argo CD
# to refresh straight away.
#
#   ./scripts/enable-app.sh gateway
#   ./scripts/enable-app.sh cert-manager cert-issuers gateway-ingress
set -euo pipefail

[ $# -ge 1 ] || { echo "usage: $0 <app> [<app> ...]" >&2; exit 2; }
cd "$(dirname "$0")/.."

for app in "$@"; do
  [ -f "apps-staged/$app.yaml" ] || { echo "apps-staged/$app.yaml not found (already enabled, or wrong name?)" >&2; exit 1; }
  git mv "apps-staged/$app.yaml" "apps/$app.yaml"
done

git commit -m "Enable $*"
git push

# Do not wait for the next poll
kubectl -n argocd annotate application root argocd.argoproj.io/refresh=hard --overwrite >/dev/null
echo "Enabled: $*.  Watch with:  kubectl -n argocd get applications -w"
