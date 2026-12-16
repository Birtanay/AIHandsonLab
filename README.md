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

## Lab to production mapping

| Lab | AWS | Azure | GCP |
|---|---|---|---|
| LM Studio | vLLM on EKS GPU nodes (g5/g6) + Karpenter, weights in S3 | AKS GPU pools | GKE GPU node pools |
| Fully managed model | Bedrock | Azure OpenAI / AI Foundry | Vertex AI |
| LiteLLM | LiteLLM, Portkey, Kong AI Gateway, or cloud API gateway | APIM (AI gateway feature) | Apigee |
| Sealed Secrets | External Secrets + Secrets Manager | External Secrets + Key Vault | External Secrets + Secret Manager |
| ServiceAccount token | IRSA / EKS Pod Identity | Workload Identity | Workload Identity |
| Self-signed CA | ACM / ACM Private CA | Key Vault certificates | Certificate Authority Service |
