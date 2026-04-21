#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Health Check
# Shows the current state of all agents, models, MCP servers, and pods.

CYAN='\033[0;36m'  GREEN='\033[0;32m'  YELLOW='\033[1;33m'
BOLD='\033[1m'     NC='\033[0m'

section() { printf "\n${CYAN}${BOLD}── %s ──${NC}\n\n" "$1"; }

section "Model Configs"
kubectl get modelconfigs -n kagent -o custom-columns=\
'NAME:.metadata.name,PROVIDER:.spec.provider,MODEL:.spec.model'

section "Agents"
kubectl get agents -n kagent -o custom-columns=\
'NAME:.metadata.name,TYPE:.spec.type,MODEL:.spec.declarative.modelConfig,READY:.status.conditions[?(@.type=="Ready")].status,ACCEPTED:.status.conditions[?(@.type=="Accepted")].status'

section "MCP Tool Servers"
kubectl get remotemcpservers -n kagent -o custom-columns=\
'NAME:.metadata.name,PROTOCOL:.spec.protocol,URL:.spec.url,ACCEPTED:.status.conditions[?(@.type=="Accepted")].status' 2>/dev/null || echo "(none)"

section "Pods"
kubectl get pods -n kagent -o custom-columns=\
'NAME:.metadata.name,STATUS:.status.phase,READY:.status.containerStatuses[0].ready,RESTARTS:.status.containerStatuses[0].restartCount' \
  --sort-by=.metadata.name

section "Controller Health"
READY=$(kubectl get pods -n kagent -l app.kubernetes.io/name=kagent,app.kubernetes.io/component=controller \
  -o jsonpath='{.items[0].status.conditions[?(@.type=="Ready")].status}' 2>/dev/null || true)
if [[ "$READY" == "True" ]]; then
  printf "${GREEN}✓ Controller pod ready${NC}\n"
else
  printf "${YELLOW}⚠ Controller pod not ready yet${NC}\n"
fi

printf "\n${GREEN}${BOLD}Status check complete.${NC}\n\n"
