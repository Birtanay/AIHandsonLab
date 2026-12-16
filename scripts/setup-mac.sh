#!/usr/bin/env bash
# One-time setup for the lab on macOS (Apple Silicon). Safe to re-run.
#
# Installs with Homebrew: Docker Desktop, LM Studio, k3d, kubectl, helm,
# kubeseal, jq, GitHub CLI (gh). Then checks that everything answers.
#
#   ./scripts/setup-mac.sh
set -euo pipefail

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
ok()   { printf '    ok  %s\n' "$*"; }
warn() { printf '    !!  %s\n' "$*"; }

say "Machine"
ram_gb=$(( $(sysctl -n hw.memsize) / 1024 / 1024 / 1024 ))
echo "    $(sysctl -n machdep.cpu.brand_string), ${ram_gb} GB RAM, macOS $(sw_vers -productVersion)"
if [ "$ram_gb" -lt 16 ]; then
  warn "Under 16 GB: use only the tiny model and skip step 6.2 (Prometheus)."
fi

say "Homebrew"
if ! command -v brew >/dev/null 2>&1; then
  echo "    Homebrew is not installed. Install it first (it asks for your password):"
  echo '    /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"'
  echo "    Then open a new terminal and run this script again."
  exit 1
fi
ok "$(brew --version | head -1)"

say "Command-line tools"
for formula in k3d kubernetes-cli helm kubeseal jq git gh; do
  if brew list --formula "$formula" >/dev/null 2>&1; then
    ok "$formula (already installed)"
  else
    brew install "$formula"
  fi
done

say "Apps"
if [ -d "/Applications/Docker.app" ] || command -v docker >/dev/null 2>&1; then
  ok "Docker (already installed)"
else
  brew install --cask docker
fi
if [ -d "/Applications/LM Studio.app" ]; then
  ok "LM Studio (already installed)"
else
  brew install --cask lm-studio
fi

say "Docker engine"
if docker info >/dev/null 2>&1; then
  mem_gb=$(( $(docker info --format '{{.MemTotal}}') / 1024 / 1024 / 1024 ))
  ok "running, ${mem_gb} GB available to containers"
  if [ "$mem_gb" -lt 6 ]; then
    warn "Give Docker at least 6 GB: Docker Desktop > Settings > Resources > Memory."
  fi
else
  warn "Docker is not running. Open Docker Desktop, wait for it to start, then re-run this script."
fi

say "LM Studio CLI (lms)"
if command -v lms >/dev/null 2>&1; then
  ok "lms found at $(command -v lms)"
elif [ -x "$HOME/.lmstudio/bin/lms" ]; then
  "$HOME/.lmstudio/bin/lms" bootstrap || true
  warn "lms was just added to your PATH. Open a new terminal before step 3."
else
  warn "Open the LM Studio app once (it installs lms), then open a new terminal."
fi

say "GitHub sign-in (needed for git push)"
if gh auth status >/dev/null 2>&1; then
  ok "gh is signed in to GitHub"
else
  warn "Not signed in yet. Run: gh auth login   (see RUNBOOK step 0.3 b)"
fi

say "Versions"
k3d version | head -1
kubectl version --client 2>/dev/null | head -1
helm version --short
kubeseal --version
jq --version

say "Done"
echo "    Next: RUNBOOK.md step 0.3 (GitHub repo)."
