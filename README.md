# Multi-Agent SRE Pipeline with kagent + Amazon Bedrock

A Kubernetes-native multi-agent SRE system built with [kagent](https://kagent.dev) that autonomously diagnoses and remediates cluster incidents. Five specialist agents coordinate through the A2A (Agent-to-Agent) protocol, powered by LLMs served via Amazon Bedrock's OpenAI-compatible Mantle endpoint.

Based on the [NextWork project guide](https://learn.nextwork.org/projects/39c3c0b0-c5a1-4980-82bf-b8dd44c0230b) with significant corrections and enhancements documented below.

## Architecture

```
                        ┌─────────────────────────────────────┐
                        │                                     │
                        │         sre-orchestrator            │
                        │           DeepSeek V3.2             │
                        │                                     │
                        │   Coordinates incident response.    │
                        │   Delegates to specialist agents.   │
                        │                                     │
                        └──────────────┬──────────────────────┘
                                       │
                                       │  delegates via
                                       │  agents-as-tools
                                       │
            ┌──────────────────────────┼───────────────────────────┐
            │                          │                           │
            ▼                          ▼                           ▼
 ┌──────────────────────┐  ┌──────────────────────┐  ┌──────────────────────┐
 │                      │  │                      │  │                      │
 │  sre-diagnostician   │  │   sre-remediator     │  │    sre-architect     │
 │    GPT-OSS-120B      │  │    GPT-OSS-120B      │  │    DeepSeek V3.2     │
 │                      │  │                      │  │                      │
 │  READ-ONLY           │  │  PATCH / DELETE      │  │  DESIGN ONLY         │
 │  Investigate cluster │  │  Quick fixes         │  │  No cluster tools    │
 │  + Memory (30 days)  │  │                      │  │                      │
 │                      │  │                      │  │                      │
 └──────────┬───────────┘  └──────────┬───────────┘  └──────────┬───────────┘
            │                         │                          │
            │                         │                 ┌────────▼──────────┐
            │                         │                 │                   │
            │                         │                 │   sre-builder     │
            │                         │                 │  Qwen3 Coder 480B │
            │                         │                 │                   │
            │                         │                 │  CREATE / APPLY   │
            │                         │                 │  HITL approval    │
            │                         │                 │                   │
            │                         │                 └────────┬──────────┘
            │                         │                          │
            ▼                         ▼                          ▼
 ┌─────────────────────────────────────────────────────────────────────────┐
 │                                                                         │
 │                      kagent-tool-server  (MCP)                          │
 │                                                                         │
 │  k8s_get_resources        k8s_patch_resource       k8s_apply_manifest   │
 │  k8s_describe_resource    k8s_label_resource        k8s_create_resource │
 │  k8s_get_events           k8s_annotate_resource     k8s_create_resource │
 │  k8s_get_pod_logs         k8s_delete_resource         _from_url         │
 │  k8s_get_resource_yaml                                                  │
 │                                                                         │
 └─────────────────────────────────┬───────────────────────────────────────┘
                                   │
                                   ▼
 ┌─────────────────────────────────────────────────────────────────────────┐
 │                                                                         │
 │                         Kubernetes  Cluster                             │
 │                                                                         │
 │          namespaces  ·  deployments  ·  configmaps  ·  pods             │
 │          events  ·  services  ·  secrets  ·  replicasets                │
 │                                                                         │
 └─────────────────────────────────────────────────────────────────────────┘
```

### Agent Roles

| Agent | Model | Provider | Responsibility |
|-------|-------|----------|---------------|
| **sre-orchestrator** | DeepSeek V3.2 | Bedrock Mantle | Coordinates incident response, delegates to specialists |
| **sre-diagnostician** | GPT-OSS-120B | Bedrock Mantle | Read-only cluster investigation + memory across sessions |
| **sre-architect** | DeepSeek V3.2 | Bedrock Mantle | Designs remediation plans (no direct cluster access) |
| **sre-builder** | Qwen3 Coder 480B | Bedrock Mantle | Generates and applies Kubernetes manifests (HITL gated) |
| **sre-remediator** | GPT-OSS-120B | Bedrock Mantle | Patches existing resources, quick fixes |

### Workflow

1. User sends an incident report (or alert JSON) to the **orchestrator** via the A2A `message/send` protocol
2. Orchestrator delegates to **diagnostician** for live cluster investigation
3. Based on findings:
   - Quick fixes (wrong image tag, bad config) → **remediator** patches in-place
   - Missing resources → **architect** designs a plan → **builder** implements it (with HITL approval)
4. Orchestrator summarizes the full outcome

## Prerequisites

- Kubernetes cluster (tested on minikube v1.38+)
- [kagent](https://kagent.dev) installed via Helm (OCI chart)
- AWS account with Bedrock access enabled (us-east-2 recommended)
- AWS IAM credentials + [Bedrock API key](https://docs.aws.amazon.com/bedrock/latest/userguide/api-keys.html)
- Python 3.x (for OpenSRE and demo scripts)
- [OpenSRE CLI](https://github.com/Tracer-Cloud/opensre) (`brew install Tracer-Cloud/opensre/opensre`)

## Setup

### 1. Install kagent

kagent uses an OCI-based Helm chart (not a traditional Helm repo).

```bash
export OPENAI_API_KEY="placeholder"

helm install kagent oci://ghcr.io/kagent-dev/kagent/helm/kagent \
  -n kagent --create-namespace \
  --set agents.k8s-agent.enabled=false \
  --set agents.kgateway-agent.enabled=false \
  --set agents.istio-agent.enabled=false \
  --set agents.promql-agent.enabled=false \
  --set agents.helm-agent.enabled=false \
  --set agents.observability-agent.enabled=false \
  --set agents.cilium-debug-agent.enabled=false \
  --set agents.cilium-manager-agent.enabled=false \
  --set agents.cilium-policy-agent.enabled=false \
  --set agents.argo-rollouts-agent.enabled=false
```

> **Why disable the built-in agents?** The chart ships 10 sample agents that all require a `default-model-config` secret. Without it, they crash with `CreateContainerConfigError`. Disabling them keeps the namespace clean for your own agents.

### 2. Create the Kubernetes secret

The secret needs AWS IAM credentials (for the agent pod runtime) and a Bedrock API key (for model access via the Mantle endpoint).

```bash
kubectl create secret generic kagent-bedrock-aws -n kagent \
  --from-literal=AWS_ACCESS_KEY_ID=<your-access-key> \
  --from-literal=AWS_SECRET_ACCESS_KEY=<your-secret-key> \
  --from-literal=BEDROCK_API_KEY=<your-bedrock-api-key> \
  --from-literal=AWS_SESSION_TOKEN=""
```

> **All four keys are required.** The kagent runtime expects `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_SESSION_TOKEN` even if some are empty strings. A secret with only `BEDROCK_API_KEY` causes `CreateContainerConfigError` on pod startup.

### 3. Discover available models

Bedrock API keys work with the **Mantle** endpoint (OpenAI-compatible). List what's available in your region:

```bash
curl -s "https://bedrock-mantle.<your-region>.api.aws/v1/models" \
  -H "Authorization: Bearer $BEDROCK_API_KEY" \
  | python3 -c "import sys,json; [print(m['id']) for m in json.load(sys.stdin)['data']]"
```

### 4. Deploy ModelConfigs and agents

```bash
kubectl apply -f agents/bedrock-modelconfig.yaml
kubectl apply -f agents/sre-orchestrator.yaml \
              -f agents/sre-architect.yaml \
              -f agents/sre-diagnostician.yaml \
              -f agents/sre-remediator.yaml \
              -f agents/sre-builder.yaml
```

Or use the deploy script:

```bash
./demo/05-deploy-agents.sh
```

### 5. Verify

```bash
./demo/00-status.sh
```

All agents should show `READY: True` and `ACCEPTED: True`.

## Demo

Run the full incident response demo end-to-end:

```bash
./demo/00-status.sh        # check fleet health
./demo/01-break-app.sh     # deploy broken app (bad image + missing ConfigMap)
./demo/02-investigate.sh   # send alert to orchestrator via A2A message/send
./demo/04-open-ui.sh       # review the conversation + approve HITL in the web UI
./demo/03-cleanup.sh       # reset for next run
```

### What the broken workload tests

`broken-workload.yaml` deploys a Deployment with two intentional bugs:
1. **`nginx:nonexistent-tag`** — triggers `ImagePullBackOff`
2. **References ConfigMap `app-config`** that doesn't exist

The agent team should: diagnose both issues → patch the image tag → create the missing ConfigMap → verify the pod comes up healthy.

### A2A Protocol

The `02-investigate.sh` script uses the **A2A JSON-RPC protocol** (`message/send`) to invoke agents, not the REST sessions API. The correct endpoint is:

```
POST /api/a2a/{namespace}/{agent-name}/
```

With a JSON-RPC payload:

```json
{
  "jsonrpc": "2.0",
  "id": "<uuid>",
  "method": "message/send",
  "params": {
    "message": {
      "role": "user",
      "parts": [{"kind": "text", "text": "your prompt here"}]
    }
  }
}
```

HITL approval prompts return `"status": {"state": "input-required"}` and should be handled through the kagent web UI.

## Secret Mission: Agent Memory

The Diagnostician agent has memory enabled so it retains context across investigations. Memory is configured via a `memory` block in the agent spec:

```yaml
declarative:
  memory:
    modelConfig: bedrock-deepseek
    ttlDays: 30
```

This gives the agent three additional tools: `save_memory`, `load_memory`, and `prefetch_memory`. Key information is automatically extracted and stored in a vector database for similarity search.

### Memory requires pgvector

Agent memory uses PostgreSQL with the pgvector extension. The bundled PostgreSQL that ships with kagent does **not** include pgvector. Attempting to enable it via Helm:

```bash
helm upgrade kagent oci://ghcr.io/kagent-dev/kagent/helm/kagent \
  -n kagent --set database.postgres.vectorEnabled=true
```

crashes the controller with:

```
failed to create vector extension: ERROR: extension "vector" is not available
```

**To use memory in production**, either:
- Use an external PostgreSQL with pgvector installed (e.g., Amazon RDS with pgvector)
- Replace the bundled PostgreSQL image with one that includes the extension (e.g., `pgvector/pgvector:pg18`)

The memory CRD configuration is applied and accepted by kagent regardless, so the agent is "memory-ready" once the database supports it.

## Project Structure

```
ai-sre-k8s/
├── agents/
│   ├── bedrock-modelconfig.yaml    # ModelConfigs (DeepSeek, GPT-OSS, Qwen3 Coder)
│   ├── sre-orchestrator.yaml       # Coordinator agent (agents-as-tools)
│   ├── sre-diagnostician.yaml      # Read-only investigator + memory
│   ├── sre-architect.yaml          # Remediation planner (no tools)
│   ├── sre-builder.yaml            # Manifest generator + applier (HITL)
│   └── sre-remediator.yaml         # In-place patcher
├── demo/
│   ├── 00-status.sh                # Health check
│   ├── 01-break-app.sh             # Deploy broken workload
│   ├── 02-investigate.sh           # Trigger agent investigation via A2A
│   ├── 03-cleanup.sh               # Delete test namespace
│   ├── 04-open-ui.sh               # Open kagent web UI
│   └── 05-deploy-agents.sh         # Apply all agent resources
├── broken-workload.yaml            # Intentionally broken Deployment
├── broken-app-alert.json           # Alert payload for the orchestrator
└── README.md
```

## Bedrock Mantle Configuration Reference

### Endpoint

The Mantle endpoint provides an OpenAI-compatible API authenticated with a Bedrock API key as a Bearer token.

| Setting | Value |
|---------|-------|
| Base URL | `https://bedrock-mantle.<region>.api.aws/v1` |
| Auth | `Authorization: Bearer <BEDROCK_API_KEY>` |
| kagent provider | `OpenAI` (not `Bedrock`) |

### ModelConfig pattern

```yaml
apiVersion: kagent.dev/v1alpha2
kind: ModelConfig
metadata:
  name: bedrock-deepseek
  namespace: kagent
spec:
  apiKeySecret: kagent-bedrock-aws
  apiKeySecretKey: BEDROCK_API_KEY
  model: deepseek.v3.2
  provider: OpenAI
  openAI:
    baseUrl: "https://bedrock-mantle.us-east-2.api.aws/v1"
```

### Agent env var injection

Every agent needs AWS credentials injected via `deployment.env`:

```yaml
spec:
  declarative:
    deployment:
      env:
        - name: AWS_ACCESS_KEY_ID
          valueFrom:
            secretKeyRef:
              name: kagent-bedrock-aws
              key: AWS_ACCESS_KEY_ID
        - name: AWS_SECRET_ACCESS_KEY
          valueFrom:
            secretKeyRef:
              name: kagent-bedrock-aws
              key: AWS_SECRET_ACCESS_KEY
        - name: AWS_SESSION_TOKEN
          valueFrom:
            secretKeyRef:
              name: kagent-bedrock-aws
              key: AWS_SESSION_TOKEN
```

---

## Corrections to the NextWork Project Guide

Issues encountered while building this project, mapped to each step of the guide.

### Step 1 — kagent Installation

**Issue: `kagent install --profile minimal` is not the current installation method.**
kagent now uses an OCI-based Helm chart. The correct command is:

```bash
helm install kagent oci://ghcr.io/kagent-dev/kagent/helm/kagent -n kagent --create-namespace
```

There is no traditional `helm repo add kagent ...` repository. Attempting `helm repo add kagent https://kagent-dev.github.io/kagent` returns `404 Not Found`.

**Issue: The chart deploys 10 built-in sample agents by default.**
These agents (k8s-agent, helm-agent, istio-agent, cilium agents, argo-rollouts-agent, etc.) all require a `default-model-config` ModelConfig that doesn't exist, causing `CreateContainerConfigError` on every pod. Disable them with `--set agents.<name>.enabled=false` for each one.

### Step 2 — Configure Bedrock and OpenRouter Model Providers

**Issue: `provider: Bedrock` native integration requires specific secret keys AND env var injection.**
The guide creates a `bedrock-credentials` secret with IAM keys and a ModelConfig with `provider: Bedrock`. This works only if the agent YAML also includes a `deployment.env` block injecting `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_SESSION_TOKEN` from the secret. Without this, pods fail with `CreateContainerConfigError: couldn't find key AWS_ACCESS_KEY_ID`.

**Issue: OpenRouter requires credits even with BYOK.**
If you configure Bedrock BYOK in OpenRouter, OpenRouter still charges a small percentage fee deducted from your credit balance. A zero-credit account returns `402 Payment Required` even with BYOK active. Each API key also has a monthly budget limit that must be raised at [openrouter.ai/settings/keys](https://openrouter.ai/settings/keys).

**Recommended fix: Use the Bedrock Mantle endpoint directly.**
Instead of `provider: Bedrock` or routing through OpenRouter, use `provider: OpenAI` pointed at the Bedrock Mantle endpoint (`https://bedrock-mantle.<region>.api.aws/v1`). This uses your Bedrock API key as a Bearer token with zero middleman costs.

### Step 2 — Bedrock Endpoint URLs

**Issue: Two different Bedrock endpoints exist and they are NOT interchangeable.**

| Endpoint | URL | Auth | Claude available? |
|----------|-----|------|:-:|
| **Mantle** (OpenAI-compatible) | `bedrock-mantle.<region>.api.aws/v1` | Bedrock API Key (Bearer) | No |
| **Runtime** (native API) | `bedrock-runtime.<region>.amazonaws.com` | SigV4 (IAM) | Yes |

The [cloudnativedeepdive.com guide](https://www.cloudnativedeepdive.com/implem/) references `bedrock-runtime.us-east-1.amazonaws.com/openai/v1` but this path returns `UnknownOperationException`. The OpenAI-compatible endpoint is **Mantle**, not Runtime.

### Step 2 — Claude Models Not Available on Mantle

**Issue: The guide uses `us.anthropic.claude-sonnet-4-20250514-v1:0` for the Bedrock ModelConfig.**
Anthropic Claude models are NOT served through the Bedrock Mantle (OpenAI-compatible) endpoint. They are only available via the native Bedrock Runtime API with SigV4 auth, or through third-party routers like OpenRouter.

**Recommended fix:** Use models actually available on Mantle. Query `/v1/models` to check your region. Strong alternatives:
- `deepseek.v3.2` — reasoning and coordination
- `openai.gpt-oss-120b` — general purpose, very cheap
- `qwen.qwen3-coder-480b-a35b-instruct` — code/manifest generation
- `mistral.mistral-large-3-675b-instruct` — reasoning alternative

### Step 2 — Cross-Region Model ID Prefixes

**Issue:** Model IDs with `us.` or `global.` prefixes (e.g., `us.anthropic.claude-opus-4-6-v1`) are for the native Bedrock Runtime's cross-region inference profiles. The Mantle endpoint uses base model IDs without prefixes (e.g., `deepseek.v3.2`).

### Step 3 — Agent Tool Format

**Issue: The guide uses a flat tool name format that doesn't match the actual kagent v1alpha2 API.**

The guide shows:
```yaml
tools:
  - name: kagent.tools.k8s.GetResources
```

The actual kagent v1alpha2 API uses MCP server tool references:
```yaml
tools:
  - type: McpServer
    mcpServer:
      apiGroup: kagent.dev
      kind: RemoteMCPServer
      name: kagent-tool-server
      toolNames:
        - k8s_get_resources
```

Tool names use `snake_case` (e.g., `k8s_get_resources`), not PascalCase (`GetResources`).

### Step 3 — requireApproval Placement

**Issue: The guide places `requireApproval` under `declarative`, but it belongs inside the `mcpServer` tool definition.**

Guide shows:
```yaml
declarative:
  requireApproval:
    - kagent.tools.k8s.DeleteResource
```

Correct format:
```yaml
tools:
  - type: McpServer
    mcpServer:
      name: kagent-tool-server
      toolNames:
        - k8s_delete_resource
      requireApproval:
        - k8s_delete_resource
```

### Step 3 — ModelConfig Placement in Agent YAML

**Issue: The guide places `modelConfig` directly under `spec`, but it belongs under `spec.declarative`.**

Guide shows:
```yaml
spec:
  type: Declarative
  modelConfig: bedrock-native
  declarative:
    systemMessage: ...
```

Correct format:
```yaml
spec:
  type: Declarative
  declarative:
    modelConfig: bedrock-native
    systemMessage: ...
```

### Step 5 — OpenSRE Alert Fixture Path

**Issue:** The guide references `opensre investigate -i tests/e2e/kubernetes/fixtures/datadog_k8s_alert.json`, but this path doesn't exist in a fresh setup. Use the included `broken-app-alert.json` or run `opensre investigate` interactively instead.

### Step 6 — Invoking Agents via API

**Issue: The guide uses the kagent dashboard chat as the only invocation method.**
For programmatic/scripted invocation, use the A2A JSON-RPC protocol at `/api/a2a/{namespace}/{agent-name}/` with method `message/send`. The REST sessions API (`POST /api/sessions/{id}/events`) is internal to the agent runtime and returns `403 Session does not belong to this agent` when called externally.

### Secret Mission — Memory TTL Field

**Issue: The guide uses `ttl: 604800` (seconds), but the actual CRD field is `ttlDays` (integer, days).**

Guide shows:
```yaml
memory:
  modelConfig: bedrock-native
  ttl: 604800
```

Correct format:
```yaml
memory:
  modelConfig: bedrock-deepseek
  ttlDays: 30
```

### Secret Mission — pgvector Not Available in Bundled PostgreSQL

**Issue: `helm upgrade kagent ... --set database.postgres.vectorEnabled=true` crashes the controller.**
The bundled PostgreSQL image (`postgres:18`) does not include the pgvector extension. Enabling `vectorEnabled=true` causes the controller to crash with `failed to create vector extension: ERROR: extension "vector" is not available`. The memory CRD configuration is accepted by kagent, but memory storage won't function until the database supports pgvector.

### General — Helm Chart Is OCI-Based

**Issue:** `helm upgrade kagent kagent/kagent ...` fails with `Error: repo kagent not found`. kagent does not publish a traditional Helm repository. Use the OCI registry:

```bash
helm upgrade kagent oci://ghcr.io/kagent-dev/kagent/helm/kagent -n kagent --reuse-values
```

### General — Pods Must Be Restarted After ModelConfig Changes

Changing a ModelConfig in the cluster does NOT automatically propagate to running agent pods. Always restart after config changes:

```bash
kubectl rollout restart deploy/sre-orchestrator deploy/sre-architect \
  deploy/sre-diagnostician deploy/sre-remediator deploy/sre-builder -n kagent
```

### General — Secret Must Contain All Expected Keys

The kagent runtime expects `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, and `AWS_SESSION_TOKEN` in the secret even if some are empty strings. A secret with only `BEDROCK_API_KEY` causes `CreateContainerConfigError` on pod startup.
