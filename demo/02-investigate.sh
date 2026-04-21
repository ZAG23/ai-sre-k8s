#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Trigger Agent Investigation
# Sends the broken-app alert to the sre-orchestrator via A2A message/send
# and displays the full multi-agent conversation.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CYAN='\033[0;36m'  GREEN='\033[0;32m'  YELLOW='\033[1;33m'  RED='\033[0;31m'
BOLD='\033[1m'     DIM='\033[2m'       NC='\033[0m'

KAGENT_PORT=${KAGENT_PORT:-8083}
API="http://localhost:${KAGENT_PORT}"
AGENT_NS="kagent"
AGENT_NAME="sre-orchestrator"
USER_ID="demo-user"

PF_PID=""
cleanup() { [[ -n "$PF_PID" ]] && kill "$PF_PID" 2>/dev/null || true; }
trap cleanup EXIT

# ── Port-forward (skip if already listening) ──
if ! curl -sf "${API}/health" >/dev/null 2>&1; then
  printf "${DIM}Starting port-forward to kagent-controller...${NC}\n"
  kubectl port-forward -n "$AGENT_NS" svc/kagent-controller "${KAGENT_PORT}:8083" &>/dev/null &
  PF_PID=$!
  sleep 2
  if ! kill -0 "$PF_PID" 2>/dev/null; then
    printf "${YELLOW}Port-forward failed. Is the controller running?${NC}\n"; exit 1
  fi
fi

# ── Health check ──
printf "${DIM}Checking controller health...${NC}\n"
if ! curl -sf "${API}/health" >/dev/null 2>&1; then
  printf "${YELLOW}Controller not healthy. Run ${BOLD}./demo/00-status.sh${NC}\n"; exit 1
fi
printf "${GREEN}✓ Controller healthy${NC}\n\n"

# ── Build A2A JSON-RPC payload ──
ALERT_FILE="$REPO_ROOT/broken-app-alert.json"
PAYLOAD=$(python3 -c "
import json, uuid

with open('$ALERT_FILE') as f:
    alert = f.read()

prompt = (
    'An alert just fired. Investigate the cluster, diagnose the root cause, and fix it.\n\n'
    'Alert payload:\n' + alert
)

payload = {
    'jsonrpc': '2.0',
    'id': str(uuid.uuid4()),
    'method': 'message/send',
    'params': {
        'message': {
            'role': 'user',
            'parts': [{'kind': 'text', 'text': prompt}]
        }
    }
}
print(json.dumps(payload))
")

# ── Send via A2A message/send ──
printf "${CYAN}${BOLD}── Sending alert to ${AGENT_NAME} via A2A ──${NC}\n"
printf "${DIM}This may take 30-120s as agents coordinate...${NC}\n\n"

TMPFILE=$(mktemp)
trap 'rm -f "$TMPFILE"; [[ -n "$PF_PID" ]] && kill "$PF_PID" 2>/dev/null || true' EXIT

curl -sN -X POST "${API}/api/a2a/${AGENT_NS}/${AGENT_NAME}/" \
  -H "Content-Type: application/json" \
  -H "X-User-ID: ${USER_ID}" \
  -d "$PAYLOAD" > "$TMPFILE"

# ── Render the full agent conversation ──
python3 - "$TMPFILE" << 'PYEOF'
import json, sys, textwrap

CYAN = "\033[0;36m"
GREEN = "\033[0;32m"
YELLOW = "\033[1;33m"
RED = "\033[0;31m"
BOLD = "\033[1m"
DIM = "\033[2m"
NC = "\033[0m"

with open(sys.argv[1]) as f:
    data = json.load(f)

if data.get("error"):
    print(f"{RED}ERROR: {data['error'].get('message', data['error'])}{NC}")
    sys.exit(1)

result = data.get("result", {})
status = result.get("status", {})
state = status.get("state", "unknown")
ctx_id = result.get("contextId", "n/a")
task_id = result.get("id", "n/a")
history = result.get("history", [])

seen_texts = set()

for msg in history:
    role = msg.get("role", "")
    parts = msg.get("parts", [])

    for part in parts:
        kind = part.get("kind", "")

        if kind == "text" and role == "user":
            text = part["text"].strip()
            if text not in seen_texts:
                seen_texts.add(text)
                preview = text[:120] + "..." if len(text) > 120 else text
                print(f"{DIM}▶ User: {preview}{NC}\n")

        elif kind == "text" and role == "agent":
            text = part["text"].strip()
            clean = text.split("\u003c")[0].strip()
            if clean and clean not in seen_texts:
                seen_texts.add(clean)
                print(f"{CYAN}{BOLD}🤖 Orchestrator:{NC}")
                print(textwrap.fill(clean, width=90))
                print()

        elif kind == "data" and role == "agent":
            d = part.get("data", {})
            name = d.get("name", d.get("id", ""))
            args = d.get("args", {})
            resp = d.get("response", {})
            meta = part.get("metadata", {})
            ktype = meta.get("kagent_type", "")

            if ktype == "function_call" and "adk_request_confirmation" not in name:
                agent_label = name.replace("kagent__NS__", "")
                request_text = args.get("request", "")
                if request_text:
                    print(f"{YELLOW}{BOLD}→ Delegating to {agent_label}:{NC}")
                    print(f"  {request_text[:200]}")
                    print()

            elif ktype == "function_response":
                agent_label = name.replace("kagent__NS__", "")
                result_text = resp.get("result", "")
                if result_text and len(result_text) > 10:
                    print(f"{GREEN}{BOLD}← {agent_label} report:{NC}")
                    lines = result_text.strip().split("\n")
                    for line in lines[:40]:
                        print(f"  {line}")
                    if len(lines) > 40:
                        print(f"  ... ({len(lines) - 40} more lines)")
                    print()

            elif "adk_request_confirmation" in name:
                orig = args.get("originalFunctionCall", {})
                hint = args.get("toolConfirmation", {}).get("hint", "")
                payload_data = args.get("toolConfirmation", {}).get("payload", {})
                hitl_parts = payload_data.get("hitl_parts", [])

                print(f"{RED}{BOLD}⏸  HITL Approval Required{NC}")
                if hint:
                    print(f"  {hint}")
                for hp in hitl_parts:
                    fc = hp.get("originalFunctionCall", {})
                    fc_args = fc.get("args", {})
                    questions = fc_args.get("questions", [])
                    for q in questions:
                        print(f"  Question: {q.get('question', '')}")
                        for c in q.get("choices", []):
                            print(f"    - {c}")
                print()

print(f"{BOLD}{'─' * 60}{NC}")
print(f"  Task state  : {BOLD}{state}{NC}")
print(f"  Context ID  : {ctx_id}")
print(f"  Task ID     : {task_id}")

if state == "input-required":
    print()
    print(f"  {YELLOW}The agent is paused waiting for your approval.{NC}")
    print(f"  Open the kagent UI to approve → {BOLD}./demo/04-open-ui.sh{NC}")
elif state == "completed":
    print(f"\n  {GREEN}Pipeline completed successfully.{NC}")
PYEOF

printf "\n${GREEN}${BOLD}── Done ──${NC}\n\n"
