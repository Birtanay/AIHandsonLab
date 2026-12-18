# AI Platform - Weekend Hands-on Lab

A local Kubernetes cluster with an LLM gateway in front of a local model,
deployed through GitOps, with production-style security and observability, and
an agent calling it at the end. Runs on an Apple Silicon MacBook. Cost: £0
(a few pence if you turn on the optional Claude fallback).

**Start here: [RUNBOOK.md](RUNBOOK.md)** - every command, in order.

## Architecture

```
            ┌──────────────── k3d cluster (Docker) ────────────────┐
            │                                                       │
            │  agent (LangGraph) ──► LiteLLM gateway ──► Postgres   │
            │      ai-apps              ai-gateway                  │
            └──────────────────────────────┬────────────────────────┘
                                           │ host.k3d.internal:1234
                                           ▼
                           LM Studio on the Mac (Metal GPU)
                           └► optional: Claude API as paid fallback

Gateway: virtual keys, budgets, rate limits, fallbacks, metrics -> Prometheus / Grafana
```

The model server runs on the Mac rather than in the cluster, because containers
on macOS cannot use the Apple GPU. That also mirrors a common production shape:
the model is an endpoint outside your cluster (Bedrock, Azure OpenAI, a shared
vLLM fleet) and the platform's job is the gateway, identity and guardrails in front of it.

| Concern | Tool |
|---|---|
| Cluster | k3d (k3s in Docker) |
| GitOps | Argo CD, app-of-apps |
| Model serving | LM Studio (OpenAI-compatible server, Metal) |
| Gateway | LiteLLM proxy + Postgres |
| Network isolation | NetworkPolicy |
| Secrets in Git | Sealed Secrets |
| TLS | cert-manager, self-signed CA |
| Admission policy | OPA Gatekeeper |
| Observability | kube-prometheus-stack |
| Agent | LangGraph, read-only Kubernetes tools |

## Repository layout

```
bootstrap/      Argo CD Helm values + the root (app-of-apps) Application
apps/           Argo CD Applications that are switched ON
apps-staged/    Applications waiting for their lab step (moved into apps/ one by one)
values/         Helm values for third-party charts
manifests/      Plain Kubernetes YAML owned by this repo
agent/          The LangGraph agent (Python + Dockerfile)
scripts/        Bash helpers (setup-mac.sh first)
tests/          Request bodies for the gateway tests
cluster/        k3d cluster definition
```

## Results so far

Measured on 18 December 2026 with `qwen/qwen3-4b-2507` in LM Studio. These are
single runs on a laptop, so treat them as indicative.

| Measurement | Result |
|---|---|
| Size of the weights | 2.28 GB (2.12 GiB) |
| Time to load the model | 3.6 to 5.1 s |
| Output speed on the Apple GPU | about 60 tokens/s (includes the wait for the first token) |
| Longest prompt tested | 20,012 tokens, with a 32,768-token context |

Findings:

- **Reported size is weights only.** `lms ps` shows 2.28 GB at both 4,096 and
  32,768 tokens of context; it does not include the KV cache.
- **The KV cache can outgrow the model.** Estimated, not measured: about 0.6 GB
  for a full 4,096-token context and about 4.8 GB for 32,768 tokens.
- **LM Studio's `--estimate-only` did not help here.** It gave 2.97 GiB for both
  context lengths, marked as low confidence.
- **No CPU figure yet.** `--gpu off` gave the same speed as `--gpu max`, so it
  appears to have had no effect on this build of the model.

## Lab to production mapping

| Lab | AWS | Azure | GCP |
|---|---|---|---|
| LM Studio | vLLM on EKS GPU nodes (g5/g6) + Karpenter, weights in S3 | AKS GPU pools | GKE GPU node pools |
| Fully managed model | Bedrock | Azure OpenAI / AI Foundry | Vertex AI |
| LiteLLM | LiteLLM, Portkey, Kong AI Gateway, or cloud API gateway | APIM (AI gateway feature) | Apigee |
| Sealed Secrets | External Secrets + Secrets Manager | External Secrets + Key Vault | External Secrets + Secret Manager |
| ServiceAccount token | IRSA / EKS Pod Identity | Workload Identity | Workload Identity |
| Self-signed CA | ACM / ACM Private CA | Key Vault certificates | Certificate Authority Service |
