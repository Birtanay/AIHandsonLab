#!/usr/bin/env bash
# Points every Argo CD Application at your own Git repository.
#
#   ./scripts/set-repo-url.sh https://github.com/<you>/AIHandsonLab.git
set -euo pipefail

repo_url="${1:?usage: $0 <https git url of your repo>}"
placeholder='https://github.com/YOUR_GITHUB_USER/AIHandsonLab.git'
root="$(cd "$(dirname "$0")/.." && pwd)"

changed=0
for f in "$root"/bootstrap/*.yaml "$root"/apps/*.yaml "$root"/apps-staged/*.yaml; do
  if grep -qF "$placeholder" "$f"; then
    # macOS sed needs the empty '' after -i
    sed -i '' "s#${placeholder}#${repo_url}#g" "$f"
    changed=$((changed + 1))
  fi
done
echo "Updated $changed file(s) to use $repo_url"
