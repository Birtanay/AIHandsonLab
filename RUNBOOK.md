# Runbook - AI Platform Weekend Lab (macOS + LM Studio)

Every command in order, for an **Apple Silicon Mac** with zsh, working from
`~/codes/AIHandsonLab`. Run commands from the repo root unless a step says otherwise.

| Day | Step | Time |
|---|---|---|
| Before | 0. Tools and Git | 45 min |
| Sat | 1. Concepts | 1 hr |
| Sat | 2. Cluster and GitOps | 1.5 hrs |
| Sat | 3. Model hosting (LM Studio) | 1.5 hrs |
| Sat | 4. Gateway | 2-3 hrs |
| Sun | 5. Security | 2-3 hrs |
| Sun | 6. Observability | 1.5 hrs |
| Sun | 7. Agent | 2 hrs |
| Sun | 8. Write-up | 1 hr |

**Only one day?** Do steps 0, 2, 3, 4 and 5.

**Status of this runbook:** the YAML, Python and shell scripts have been
syntax-checked, but the lab has not been run end to end. Chart versions are
semver ranges so they resolve to something current; expect the odd value name
to have moved and use the Troubleshooting section at the end.

## How it fits together

```
k3d cluster (inside Docker Desktop)                    the Mac itself
┌───────────────────────────────────────────┐
│ ai-apps        ai-gateway                 │
│ agent ───────► LiteLLM ──► Postgres       │
│                   │                       │
└───────────────────┼───────────────────────┘
                    └── host.k3d.internal:1234 ──► LM Studio (Metal GPU)
```

LM Studio runs on the Mac, not in the cluster: containers on macOS cannot use the
Apple GPU, and LM Studio on Metal is many times faster than a CPU-only pod.
`host.k3d.internal` is a DNS name k3d adds to the cluster that points at the Mac.

**GitOps flow.** Argo CD watches the `apps/` folder (the "root" app). Each file
in it is one component. Components not switched on yet sit in `apps-staged/`.
To deploy one you move its file, commit and push:

```bash
./scripts/enable-app.sh gateway
```

Nothing is `kubectl apply`-ed by hand after step 2, apart from the first
versions of the Secrets (fixed in step 5).

```bash
kubectl -n argocd get applications              # SYNC STATUS and HEALTH per component
kubectl -n argocd describe application <name>   # why something is not syncing
```

---

## 0. Tools and Git (45 min)

### 0.1 Install everything

The repo is already in `~/codes/AIHandsonLab` with Git initialised (branch
`main`, files staged, no commit yet).

```bash
cd ~/codes/AIHandsonLab
chmod +x scripts/*.sh
./scripts/setup-mac.sh
```

It installs with Homebrew: Docker Desktop, LM Studio, `k3d`, `kubectl`, `helm`,
`kubeseal`, `jq`, and the GitHub CLI `gh`. If Homebrew is missing it prints the install command and stops.
Re-run it until every line says `ok`: you will need to open **Docker Desktop**
and **LM Studio** once each in between (both ask for permissions on first launch).

### 0.2 Memory

On a Mac the model does not run in Docker, so Docker needs less than you might expect.
In Docker Desktop > Settings > Resources set **Memory to 6-8 GB**; LM Studio uses
the rest of the unified memory for the model.

| Mac RAM | Docker memory | Models to use |
|---|---|---|
| 16 GB | 6 GB | both models below; skip Prometheus (6.2) if it gets tight |
| 24 GB+ | 8 GB | both models, full stack |

### 0.3 GitHub repo and first commit

**a) Create the repo.** On github.com create an empty **public** repo called
`AIHandsonLab` (no README, no licence). Public means Argo CD can read it without
credentials. Pushing still needs you to sign in, public or not.

**b) Sign Git in to GitHub, once.** GitHub does not accept your account password
for `git push`. The GitHub CLI (installed by `setup-mac.sh`) signs you in through
the browser and stores the credential for Git:

```bash
gh auth login
#   Where do you use GitHub?            GitHub.com
#   Preferred protocol for Git?         HTTPS
#   Authenticate Git with credentials?  Yes
#   How would you like to authenticate? Login with a web browser
gh auth status      # should say "Logged in to github.com" and "Git operations protocol: https"
```

**c) Point the lab at your repo, commit and push.**

```bash
git config user.name  "Your Name"
git config user.email "you@users.noreply.github.com"   # GitHub's no-reply address keeps your real email private

./scripts/set-repo-url.sh https://github.com/<your-user>/AIHandsonLab.git

git add .
git commit -m "Initial lab scaffold"
git remote add origin https://github.com/<your-user>/AIHandsonLab.git
git push -u origin main
```

If you already committed and added the remote before signing in, just run
`gh auth login`, then `git push -u origin main` again.

**Check:** the files show on GitHub, and
`grep -r YOUR_GITHUB_USER bootstrap apps apps-staged` prints nothing.

---

# Saturday - hosting and the gateway

## 1. Concepts (1 hr)

| Concept | One-line version | See it in the lab |
|---|---|---|
| Inference vs training | Training produces the weights; inference only reads them. A platform team runs inference. | Step 3: the weights are files in `~/.lmstudio/models` that never change |
| Tokens, context window | Models read and write tokens (word pieces). The context window is the maximum for prompt + answer. Cost and latency scale with tokens. | Step 4: the `usage` block in every response |
| Why GPUs; KV cache | Generation is one token at a time; each token needs matrix maths over the whole context. The KV cache stores per-token attention state so earlier tokens are not recomputed, and it is what fills GPU memory. | Step 3.4: GPU vs CPU speed, and memory growing with context length |
| Serving engines | vLLM: production, NVIDIA GPUs, batches many requests together. LM Studio / Ollama / llama.cpp: single-user, laptop-friendly. TGI: Hugging Face's server. | Step 3 (LM Studio); the README maps it to vLLM |
| OpenAI-compatible API | `POST /v1/chat/completions` with `model` and `messages`. Nearly every tool speaks it, so backends are swappable. | Steps 3 and 4: same request body to LM Studio and to the gateway |
| What a gateway adds | One endpoint, auth, per-team cost control, routing, fallbacks, one audit trail. | Steps 4, 6 and 7 |

## 2. Cluster and GitOps (1.5 hrs)

### 2.1 Create the cluster

Docker Desktop must be running.

```bash
k3d cluster create --config cluster/k3d-config.yaml
kubectl get nodes
kubectl get pods -A        # wait until coredns, traefik, local-path-provisioner are Running
```

The config maps `localhost:8080` and `localhost:8443` to the Traefik ingress.

### 2.2 Install Argo CD (the only manual Helm install)

```bash
helm repo add argo https://argoproj.github.io/argo-helm
helm repo update
helm install argocd argo/argo-cd -n argocd --create-namespace \
  -f bootstrap/argocd-values.yaml --wait --timeout 10m
kubectl -n argocd get pods
```

UI, in a second terminal tab (leave it running):

```bash
kubectl -n argocd port-forward svc/argocd-server 8081:80
```

Admin password (user `admin`), then browse to http://localhost:8081:

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 --decode; echo
```

### 2.3 Apply the root app

```bash
kubectl apply -f bootstrap/root-app.yaml
kubectl -n argocd get applications
kubectl get ns ai-gateway ai-apps
```

**Check:** `root` and `namespaces` are `Synced` / `Healthy` and both namespaces
exist. They were created by Git, not by you.

**Try it:** `kubectl label ns ai-apps lab.ai/tier-` removes a label; within a minute Argo CD puts it back (self-heal).

## 3. Model hosting with LM Studio (1.5 hrs)

### 3.1 Download two models

Open LM Studio once so that `lms` works, then in a terminal:

```bash
lms get qwen/qwen3-4b-2507      # main model, ~2.5 GB, good at tool calling (step 7)
lms get google/gemma-3-1b       # tiny model, used as the free fallback
lms ls                          # note the exact model keys
```

If `lms get` offers a choice of formats, pick **MLX** (Apple's own format, fastest on a Mac) or GGUF.
If the keys `lms ls` shows differ from the two above, use yours everywhere below
and in `manifests/gateway/litellm-config.yaml`.

### 3.2 Start the server and talk to it

```bash
lms server start --port 1234
curl -s localhost:1234/v1/models | jq '.data[].id'
```

The same request body the gateway will use later works directly:

```bash
curl -s localhost:1234/v1/chat/completions -H "Content-Type: application/json" \
  -d '{"model":"qwen/qwen3-4b-2507","messages":[{"role":"user","content":"In one sentence, what is Kubernetes?"}],"max_tokens":80}' \
  | jq '{answer: .choices[0].message.content, usage}'
```

### 3.3 Turn on authentication

By default LM Studio's API accepts requests from anyone who can reach it. Fix that
now, the same way you would put auth in front of any model endpoint:

1. LM Studio > **Developer** tab > **Server Settings** > switch on **Require Authentication**.
2. Create an API token there and copy it (you paste it in step 4.2; do not save it in a file).
3. Check: the curl in 3.2 now returns 401; with `-H "Authorization: Bearer <token>"` it works.

In a terminal you can keep it out of your history with
`read -s LM_TOKEN` (paste, Enter), then use `"Authorization: Bearer $LM_TOKEN"`.

### 3.4 Four experiments

Keep **Activity Monitor > Memory** open next to the terminal.

**a) Cold start vs warm.** Unload everything, then time the same request twice.
The first one includes loading the weights into memory (LM Studio loads on demand):

```bash
lms unload --all
for i in 1 2; do
  curl -s -o /dev/null -w "request $i: %{time_total}s\n" localhost:1234/v1/chat/completions \
    -H "Authorization: Bearer $LM_TOKEN" -H "Content-Type: application/json" \
    -d '{"model":"qwen/qwen3-4b-2507","messages":[{"role":"user","content":"Say hi"}],"max_tokens":10}'
done
lms ps          # what is loaded, and its idle time-to-live
```

**b) Idle TTL.** Models loaded on demand are unloaded again after a period of no
use. Set it explicitly and watch the memory come back when it expires:

```bash
lms unload --all
lms load qwen/qwen3-4b-2507 --ttl 120      # unload after 2 idle minutes
lms ps
```

Production trade-off: a long TTL wastes GPU memory, a short one means cold starts.

**c) Context length costs memory (the KV cache).** Load the same model with a
small and a large context window and compare memory each time:

```bash
lms unload --all; lms load qwen/qwen3-4b-2507 --context-length 4096;  lms ps
lms unload --all; lms load qwen/qwen3-4b-2507 --context-length 32768; lms ps
```

Same weights, more memory: that difference is space reserved for the KV cache.

**d) GPU vs CPU.** Measure output tokens per second with the model fully on the
GPU, then with the GPU off:

```bash
tps() {
  curl -s -o /tmp/r.json -w "%{time_total}" localhost:1234/v1/chat/completions \
    -H "Authorization: Bearer $LM_TOKEN" -H "Content-Type: application/json" \
    -d '{"model":"qwen/qwen3-4b-2507","messages":[{"role":"user","content":"Write 150 words about clouds."}],"max_tokens":200}' \
  | awk -v t="$(jq .usage.completion_tokens /tmp/r.json)" '{printf "%d tokens in %.1fs = %.1f tokens/s\n", t, $1, t/$1}'
}
lms unload --all; lms load qwen/qwen3-4b-2507 --gpu max; tps; tps
lms unload --all; lms load qwen/qwen3-4b-2507 --gpu off; tps; tps
lms unload --all
```

Write the numbers down for the README. (The time includes waiting for the first
token, so this slightly understates generation speed.)

**Lesson:** weights, cold starts and memory are the real hosting problems, and the GPU is what makes it usable.

### 3.5 Can the cluster reach it?

Pods reach the Mac through `host.k3d.internal`:

```bash
kubectl run lm-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://host.k3d.internal:1234/v1/models
```

- `401`: it works (reachable, and authentication is on). Go to step 4.
- Timeout or "connection refused": LM Studio is listening on 127.0.0.1 only and
  Docker cannot get to it. Make it listen on all interfaces:

  ```bash
  lms server stop
  lms server start --port 1234 --bind 0.0.0.0
  ```

  Allow it if macOS asks about incoming connections. Other devices on your Wi-Fi
  can now reach port 1234 too, which is why authentication (3.3) matters. Re-run the test.

## 4. Gateway (2-3 hrs)

### 4.1 Read the config first

Open `manifests/gateway/litellm-config.yaml`. Callers ask for `local-small`; only
the gateway knows that means Qwen on LM Studio at `host.k3d.internal:1234`.
The made-up prices are there because a local model costs nothing per token,
so budgets would never trip.

### 4.2 Create the secrets

```bash
./scripts/create-gateway-secrets.sh --lmstudio     # paste the LM Studio token at the hidden prompt
kubectl -n ai-gateway get secrets
```

This is the one imperative step. Step 5 moves these into Git as SealedSecrets.

### 4.3 Deploy Postgres and LiteLLM

```bash
./scripts/enable-app.sh gateway
kubectl -n ai-gateway get pods -w
```

LiteLLM runs its database migrations on first start; allow 2-3 minutes.
If it is slow: `kubectl -n ai-gateway logs deploy/litellm -f`.

### 4.4 Reach it

In a spare terminal tab (leave it running for the rest of Saturday):

```bash
kubectl -n ai-gateway port-forward svc/litellm 4000:4000
```

```bash
curl -s localhost:4000/health/liveliness
```

Admin UI: http://localhost:4000/ui (user `admin`, password = the master key from
`./scripts/get-master-key.sh`).

### 4.5 Virtual keys for two teams

```bash
./scripts/create-keys.sh
source .local/keys.env
export LITELLM_MASTER_KEY="$(./scripts/get-master-key.sh)"
```

| Key | Models | Budget | Rate limit |
|---|---|---|---|
| team-a | local-small, local-tiny | $1.00 / 30 days | 60 requests/min |
| team-b | local-tiny only | $0.0005 / day | 3 requests/min |

### 4.6 Tests

`scripts/call.sh <key> <body>` sends a request body from `tests/` to the gateway.

**a) A normal call.** Look at `model` and `usage` in the response.

```bash
./scripts/call.sh "$TEAM_A_KEY" tests/chat-local.json
```

**b) No key.** Expect 401.

```bash
./scripts/call.sh - tests/chat-local.json --status
```

**c) Model access control.** team-b is not allowed `local-small`; expect an error naming the model.

```bash
./scripts/call.sh "$TEAM_B_KEY" tests/chat-local.json
```

**d) Rate limit, then budget.** Six quick calls as team-b: the first few return
200, then 429 (rate limit). Wait a minute and repeat a few times; once spend
passes $0.0005 the error changes to a budget-exceeded message.

```bash
for i in {1..6}; do ./scripts/call.sh "$TEAM_B_KEY" tests/chat-tiny.json --status; done
```

**e) Spend per key.** In the UI under Virtual Keys, or:

```bash
curl -s localhost:4000/key/list -H "Authorization: Bearer $LITELLM_MASTER_KEY" | jq
```

**f) Fallback (free version).** `mock_testing_fallbacks` makes LiteLLM pretend
the first model failed. The request asks for `local-small`; the response's
`model` field shows the fallback answered.

```bash
./scripts/call.sh "$TEAM_A_KEY" tests/chat-fallback.json
```

**g) A real outage.** Stop the model server and call again: both local models
are down, so the request fails cleanly with an error from the gateway rather
than hanging your app. Start it again afterwards.

```bash
lms server stop
./scripts/call.sh "$TEAM_A_KEY" tests/chat-local.json
lms server start --port 1234          # add --bind 0.0.0.0 if you needed it in 3.5
```

**h) Fallback to Claude (optional, costs pennies).** Needs an Anthropic API key
with a little credit.

```bash
./scripts/create-gateway-secrets.sh --anthropic      # paste the key at the hidden prompt
```

Uncomment the `cloud-fallback` model and the `- cloud-fallback` line in
`litellm-config.yaml`, then:

```bash
git commit -am "Add Claude fallback" && git push
kubectl -n ai-gateway rollout restart deploy/litellm     # ConfigMap and Secret changes need a restart
```

Repeat test g): with LM Studio stopped, the answer now comes from Claude, and
the `model` field in the response shows it. Same request, same key; the app never knew.

**End of Saturday.** `k3d cluster stop ai-lab` and `lms server stop` free the
memory; `k3d cluster start ai-lab` and `lms server start` bring everything back.

---

# Sunday - security, observability, agents

Restart LM Studio's server, the port-forwards you need (Argo CD on 8081, LiteLLM
on 4000), then `source .local/keys.env`.

## 5. Security (2-3 hrs)

### 5.1 NetworkPolicy

**Before.** From `ai-apps`, the model server is reachable directly, bypassing the gateway:

```bash
kubectl -n ai-apps run np-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://host.k3d.internal:1234/v1/models
```

Expect `401`: it got through to LM Studio (only the token stopped it).

```bash
./scripts/enable-app.sh network-policies
kubectl get networkpolicy -A
```

**After.** The same command now times out (curl exit code 28), while the gateway still answers:

```bash
kubectl -n ai-apps run np-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -s -m 5 -o /dev/null -w "%{http_code}\n" http://host.k3d.internal:1234/v1/models
kubectl -n ai-apps run np-test --rm -i --restart=Never --image=curlimages/curl:8.11.1 -- \
  curl -s -m 5 http://litellm.ai-gateway.svc.cluster.local:4000/health/liveliness
```

Re-run test 4.6 a) to confirm the gateway still reaches LM Studio and Postgres.
Read `manifests/network-policies/`: apps may only talk to the gateway and DNS, and
only LiteLLM may talk to Postgres. Two layers now protect the model: the network
path (only the gateway can get there) and the token (only the gateway has it).

### 5.2 Secrets in Git, safely (Sealed Secrets)

```bash
./scripts/enable-app.sh sealed-secrets
kubectl -n kube-system rollout status deploy/sealed-secrets-controller
```

Seal the existing Secrets, look at the result, commit it:

```bash
./scripts/seal-secrets.sh
cat manifests/secrets/ai-gateway-litellm-env.yaml     # encryptedData only, safe to publish
git add manifests/secrets && git commit -m "Add sealed secrets" && git push
./scripts/enable-app.sh secrets
kubectl get sealedsecrets -A
```

**Prove Git is now the source of truth.** Delete a Secret; the controller
recreates it from the SealedSecret (give it up to a minute):

```bash
kubectl -n ai-gateway delete secret litellm-db
kubectl -n ai-gateway get secret litellm-db -w
```

Running pods are not affected; they read Secrets at start-up.

**Back up the sealing key.** It exists only in this cluster; without it the files
in Git cannot be decrypted after `k3d cluster delete`:

```bash
kubectl -n kube-system get secret -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml > .local/sealing-key.yaml
chmod 600 .local/sealing-key.yaml
```

`.local/` is git-ignored. Never commit that file.

Whenever you change a Secret later (new token, step 7's agent key), run
`./scripts/seal-secrets.sh` again and commit.

Production equivalent: External Secrets Operator reading from AWS Secrets Manager / Key Vault / Secret Manager.

### 5.3 TLS on the gateway

```bash
./scripts/enable-app.sh cert-manager cert-issuers gateway-ingress
kubectl -n cert-manager get pods
kubectl get clusterissuer                     # selfsigned and lab-ca: READY True (may take a minute or two)
kubectl -n ai-gateway get certificate,ingress
```

```bash
curl -k https://llm.localtest.me:8443/health/liveliness
LITELLM_URL=https://llm.localtest.me:8443 ./scripts/call.sh "$TEAM_A_KEY" tests/chat-local.json
```

`-k` skips verification because the Mac does not trust the lab CA. See who issued the certificate:

```bash
curl -kv https://llm.localtest.me:8443/health/liveliness 2>&1 | grep -E "issuer|subject"
```

If `llm.localtest.me` does not resolve (some networks block it), add
`127.0.0.1 llm.localtest.me` to `/etc/hosts` (`sudo nano /etc/hosts`).

### 5.4 Admission policy (OPA Gatekeeper)

```bash
./scripts/enable-app.sh gatekeeper gatekeeper-policies
kubectl -n gatekeeper-system get pods
kubectl get constrainttemplates
kubectl get constraints
```

The constraints start in `dryrun`. After a minute, read the audit:

```bash
kubectl get k8srequiredlimits ai-pods-must-have-limits -o jsonpath='{.status.totalViolations}'; echo
kubectl get k8sdisallowlatesttag ai-pods-no-latest-tag -o jsonpath='{.status.totalViolations}'; echo
kubectl describe k8srequiredlimits ai-pods-must-have-limits      # lists each violating pod
```

Both should be 0. If not, fix the workload first. Then enforce: in
`manifests/gatekeeper-policies/constraints.yaml` change both `enforcementAction: dryrun` to `deny`.

```bash
git commit -am "Enforce Gatekeeper policies" && git push
```

**Test** (wait a minute for the sync):

```bash
kubectl -n ai-apps run bad1 --image=nginx:latest      # denied: :latest
kubectl -n ai-apps run bad2 --image=nginx:1.27        # denied: no limits
kubectl -n default run ok --image=nginx:1.27          # allowed: not an ai-* namespace
kubectl -n default delete pod ok
```

Dry-run, audit, then enforce is how you would introduce a policy on a live cluster.

### 5.5 Managed identities (read, nothing to deploy)

In the lab the gateway holds static tokens (LM Studio, Anthropic) in a Secret.
In the cloud a pod should hold no static keys at all:

| Cloud | Mechanism | How it works |
|---|---|---|
| AWS | IRSA or EKS Pod Identity | ServiceAccount is mapped to an IAM role; the pod gets short-lived credentials and calls Bedrock or S3 with them |
| GKE | Workload Identity | Kubernetes ServiceAccount is bound to a Google service account; used for Vertex AI |
| AKS | Workload Identity | ServiceAccount federated with a managed identity; used for Azure OpenAI |

The lab's closest equivalent is in step 7: the agent calls the Kubernetes API with
its ServiceAccount token, with no key stored anywhere.

## 6. Observability (1.5 hrs)

### 6.1 Is `/metrics` available?

```bash
curl -s localhost:4000/metrics | grep '^litellm_' | head
```

Lines starting `litellm_` mean you are good. A 401 means the
`require_auth_for_metrics_endpoint: false` setting is not applied (restart the
proxy). An empty result or a licence message means your LiteLLM version gates the
feature: skip to 6.5.

### 6.2 Deploy Prometheus and Grafana

This is the heaviest component. On a 16 GB Mac, close other apps first, or use 6.5 instead.

```bash
./scripts/enable-app.sh monitoring gateway-monitoring
kubectl -n monitoring get pods -w
```

Port-forwards (one tab each):

```bash
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```

Grafana password (user `admin`), then http://localhost:3000:

```bash
kubectl -n monitoring get secret monitoring-grafana -o jsonpath='{.data.admin-password}' | base64 --decode; echo
```

**Check:** http://localhost:9090/targets shows `serviceMonitor/ai-gateway/litellm` as UP.
If it is DOWN, the NetworkPolicy is the usual cause: Prometheus must be in the `monitoring` namespace.

### 6.3 Generate traffic

Time to first token is only recorded for **streaming** requests, so send both kinds:

```bash
for i in {1..15}; do ./scripts/call.sh "$TEAM_A_KEY" tests/chat-local.json --status; done
for i in {1..10}; do ./scripts/call.sh "$TEAM_A_KEY" tests/chat-stream.json > /dev/null; done
```

### 6.4 Queries

Try these in Prometheus, then build one Grafana dashboard with a panel for each.
Counters are exposed with a `_total` suffix. Label names vary by LiteLLM version:
type the metric name on its own first and read the labels it actually has.

| What | PromQL |
|---|---|
| Request rate | `sum(rate(litellm_proxy_total_requests_metric_total[5m]))` |
| Requests by key | `sum by (api_key_alias) (rate(litellm_proxy_total_requests_metric_total[5m]))` |
| Latency p95 | `histogram_quantile(0.95, sum by (le) (rate(litellm_request_total_latency_metric_bucket[5m])))` |
| **TTFT p95** | `histogram_quantile(0.95, sum by (le, model) (rate(litellm_llm_api_time_to_first_token_metric_bucket[5m])))` |
| **Output tokens/sec** | `sum by (model) (rate(litellm_output_tokens_metric_total[5m]))` |
| Spend per key | `sum by (api_key_alias) (increase(litellm_spend_metric_total[1h]))` |
| Budget left per key | `litellm_remaining_api_key_budget_metric` |
| Fallbacks | `sum(increase(litellm_deployment_successful_fallbacks_total[1h]))` |

**Cost per request** = spend rate / request rate:

```
sum(rate(litellm_spend_metric_total[15m])) / sum(rate(litellm_proxy_total_requests_metric_total[15m]))
```

Why these and not CPU: users feel TTFT (how long before text appears) and
tokens/sec (how fast it then streams); finance cares about cost per team.
Compare TTFT straight after `lms unload --all` with a warm model: the cold start from step 3.4 shows up here.

### 6.5 Alternative: Langfuse

Use this if metrics are gated or memory is short. It also gives a trace per
request (prompt, response, tokens, latency), which Prometheus cannot.

1. Create a project on Langfuse Cloud (it has a free tier; check the current limits) and copy the public key, secret key and host.
2. Add the three values to the `litellm-env` Secret. Easiest is to edit
   `scripts/create-gateway-secrets.sh` to add three `--from-literal` entries, run it, then `./scripts/seal-secrets.sh` and commit.
3. In `litellm-config.yaml` add `- langfuse` under `callbacks`. Commit, push, `kubectl -n ai-gateway rollout restart deploy/litellm`.

Check the exact callback name and variable names against the current LiteLLM Langfuse docs; they have changed between versions.

## 7. Agentic workflow (2 hrs)

### 7.1 Read the code

`agent/agent.py` is about 100 lines. The graph is: `model` -> if it asked for a
tool, `tools` -> back to `model` -> otherwise stop. Two read-only tools, a
recursion limit, and the model is reached through the gateway.

It uses LangGraph's `StateGraph` directly so the loop is visible. (`create_react_agent`,
which many tutorials use, is deprecated in LangGraph 1.x in favour of LangChain's `create_agent`.)

### 7.2 Build the image and load it into the cluster

```bash
docker build -t ai-lab-agent:0.1.0 agent
k3d image import ai-lab-agent:0.1.0 -c ai-lab
```

### 7.3 Give the agent its own identity, then deploy

With the LiteLLM port-forward on 4000 running:

```bash
./scripts/create-keys.sh --agent
./scripts/seal-secrets.sh
git add manifests/secrets && git commit -m "Add sealed agent key" && git push
./scripts/enable-app.sh agent
kubectl -n ai-apps get pods
```

The agent now has two identities: a **virtual key** for the gateway (budget
$0.05/day, 30 requests/min, `local-small` only) and a **ServiceAccount** for
Kubernetes (get/list pods only).

### 7.4 Ask it things

```bash
kubectl -n ai-apps exec deploy/agent -- python agent.py "List the pods in the ai-gateway namespace and tell me if any have restarted."
kubectl -n ai-apps exec deploy/agent -- python agent.py "How many pods are running in each namespace?"
```

Tool calls and results are printed as `[tool call]` / `[tool result]` lines before the answer.
Watch the LM Studio Developer tab while it runs: you can see each request the gateway forwards.

Small models are not always good at tool calling: one may answer without calling
a tool, or pass odd arguments. If that happens, try a bigger model in LM Studio
(for example a 7-8B one if your RAM allows), change `local-small` in
`litellm-config.yaml`, push and restart LiteLLM. The agent code does not change,
which is the gateway doing its job.

### 7.5 Prove the guardrails

The platform, not the prompt, is what limits the agent:

```bash
# RBAC: it cannot delete, whatever the model decides
kubectl auth can-i delete pods --as=system:serviceaccount:ai-apps:agent -n ai-gateway     # no
kubectl auth can-i list pods   --as=system:serviceaccount:ai-apps:agent -n ai-gateway     # yes

# NetworkPolicy: it cannot bypass the gateway to reach LM Studio (expect a timeout error)
kubectl -n ai-apps exec deploy/agent -- python -c "import urllib.request; urllib.request.urlopen('http://host.k3d.internal:1234/v1/models', timeout=5)"

# Model access: its key only allows local-small (expect an access error)
kubectl -n ai-apps exec deploy/agent -- env LITELLM_MODEL=local-tiny python agent.py "hello"
```

**Audit trail:** the LiteLLM UI (Logs, and Virtual Keys > `agent-k8s-reader`)
shows every call the agent made, its tokens and spend. In Grafana, filter the
step 6 panels by that key alias.

**Takeaway:** an agent is an app calling the gateway in a loop and using tools.
The platform provides identity, limits, guardrails and an audit trail.

## 8. Write-up (1 hr)

### 8.1 Pin your versions

The chart versions in `apps/*.yaml` are ranges. Record what was actually deployed
and pin it, so the repo is reproducible:

```bash
kubectl -n argocd get applications -o custom-columns=NAME:.metadata.name,REVISIONS:.status.sync.revisions
```

Replace each `targetRevision` range (`"1.*"`, `"*"` ...) with the exact chart version shown, commit and push.

### 8.2 Final checks before the repo is your portfolio piece

```bash
git status                  # .local/ must not appear
git log --oneline           # the history tells the story of the lab
git grep -n "sk-"           # must return nothing: no keys in Git
```

### 8.3 README

`README.md` already has the architecture and the lab-to-production table. Add:
what you measured (GPU vs CPU tokens/sec, cold-start time, TTFT), two or three
screenshots (Argo CD app tree, Grafana dashboard, a denied `kubectl run`), and
what you would change for production.

## Interview talking points

Each one now has something you did behind it:

- "Every model call goes through one gateway, so teams get virtual keys with budgets, and we get one place for auth, logging and fallbacks - including failover from a self-hosted model to a managed one." (4.5, 4.6)
- "Only the gateway can reach the model endpoints, by network policy and by credential, and workloads use managed identities rather than static keys." (5.1, 5.5, 7.5)
- "Gatekeeper enforces limits and image policy, rolled out dry-run first, and the whole stack is deployed through Argo CD." (5.4, 2)
- "For LLM workloads I track TTFT, tokens per second and cost per team, not just CPU and memory." (6.4)
- "Self-hosting (vLLM) vs managed (Bedrock / Azure OpenAI) depends on data residency, cost at volume and the GPU ops burden. I've measured the hosting side: cold starts, KV-cache memory, GPU vs CPU." (3.4)

---

## Teardown

```bash
k3d cluster stop ai-lab       # pause: keeps everything, frees memory
k3d cluster start ai-lab      # resume
k3d cluster delete ai-lab     # remove completely (the sealing key goes too)
lms server stop; lms unload --all
```

After a delete and re-create, the SealedSecrets in Git no longer decrypt. Either
restore the key before step 5.2 (`kubectl apply -f .local/sealing-key.yaml`, then
`kubectl -n kube-system rollout restart deploy/sealed-secrets-controller`), or
delete `manifests/secrets/` and redo 4.2 and 5.2.

## Troubleshooting

| Symptom | Likely cause and fix |
|---|---|
| `zsh: permission denied: ./scripts/...` | `chmod +x scripts/*.sh` |
| `git push`: "Password authentication is not supported" | Git is not signed in to GitHub. Run `gh auth login` (step 0.3 b), then push again. |
| `lms: command not found` | Open LM Studio once, then a new terminal. Or run `~/.lmstudio/bin/lms bootstrap`. |
| App stuck `OutOfSync` / `Unknown` | `kubectl -n argocd describe application <name>` and read the conditions. Most often the repo URL is still the placeholder, or the change was committed but not pushed. |
| `chart not found` / `no matching version` | The chart repo or version range moved. Check with `helm repo add x <repoURL>; helm search repo x/<chart> --versions`, then fix `repoURL` / `targetRevision` in `apps/<name>.yaml`. |
| Helm values seem ignored | A chart renamed a key. Compare with `helm show values <repo>/<chart>` and adjust the file in `values/`. |
| Gateway returns a connection error to the model | LM Studio server stopped (`lms server start --port 1234`), or only listening on 127.0.0.1 (see 3.5). Test from inside: `kubectl -n ai-gateway exec deploy/litellm -- python -c "import urllib.request;urllib.request.urlopen('http://host.k3d.internal:1234/v1/models')"` (a 401 error means it is reachable). |
| `host.k3d.internal` does not resolve | k3d adds it to CoreDNS at cluster start, and k3s can drop it after a restart. Check `kubectl -n kube-system get cm coredns -o yaml \| grep host.k3d`; if missing, `k3d cluster stop ai-lab && k3d cluster start ai-lab`. |
| Gateway gets 401 from LM Studio | Token in `litellm-env` does not match LM Studio. Re-run `./scripts/create-gateway-secrets.sh --lmstudio`, re-seal if step 5.2 is done, restart LiteLLM. |
| "model not found" from LM Studio | The model key in `litellm-config.yaml` differs from `lms ls`. Fix the key after `lm_studio/`, push, restart LiteLLM. |
| First request times out | The model is loading (cold start). Retry; or pre-load with `lms load <key> --ttl 3600`. |
| LiteLLM `CrashLoopBackOff` | Read `kubectl -n ai-gateway logs deploy/litellm`. Database errors: is `postgres-0` Running, do the Secrets exist? Image pull error: the pinned tag in `litellm.yaml` may be gone; pick a current one from the LiteLLM releases page. |
| LiteLLM killed during startup | Migrations took longer than the startup probe allows, or memory. Raise `failureThreshold` or the memory limit in `litellm.yaml`. |
| NetworkPolicies have no effect | You are not on k3d/k3s, or it was started with `--disable-network-policy`. |
| Agent cannot reach the Kubernetes API | The IP ranges in `manifests/network-policies/ai-apps.yaml` do not match your cluster. Compare with `kubectl get svc kubernetes` and `kubectl get nodes -o wide`. |
| Constraints fail to sync at first | Expected for a minute: the CRD appears only after Gatekeeper processes the template. Argo CD retries. |
| `kubeseal` cannot find the controller | `kubectl -n kube-system get deploy sealed-secrets-controller`. If the name differs, pass `--controller-name`. |
| SealedSecret shows "already exists and is not managed" | The annotate step in `seal-secrets.sh` was skipped. Re-run it, or delete the old Secret. |
| Everything is slow | Check Activity Monitor and `docker stats`. Unload models you are not using (`lms unload --all`), and remove the `monitoring` app (`git mv apps/monitoring.yaml apps-staged/`, commit, push; Argo CD then deletes Prometheus and Grafana). |
