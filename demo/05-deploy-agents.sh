#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Deploy/Update All Agent Resources
# Applies all ModelConfigs and Agent CRDs from the agents/ directory.
# Use after editing agent YAMLs or on a fresh cluster post-helm-install.

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CYAN='\033[0;36m'  GREEN='\033[0;32m'  YELLOW='\033[1;33m'
BOLD='\033[1m'     NC='\033[0m'

section() { printf "\n${CYAN}${BOLD}── %s ──${NC}\n\n" "$1"; }

section "Applying ModelConfigs"
kubectl apply -f "$REPO_ROOT/agents/openrouter-modelconfig.yaml"

section "Applying Agents"
for f in "$REPO_ROOT"/agents/sre-*.yaml; do
  kubectl apply -f "$f"
done

section "Verifying"
printf "${BOLD}ModelConfigs:${NC}\n"
kubectl get modelconfigs -n kagent
printf "\n${BOLD}Agents:${NC}\n"
kubectl get agents -n kagent

ALL_ACCEPTED=true
for agent in sre-orchestrator sre-diagnostician sre-architect sre-builder sre-remediator; do
  STATUS=$(kubectl get agent "$agent" -n kagent -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2>/dev/null)
  if [[ "$STATUS" != "True" ]]; then
    printf "${YELLOW}⚠ ${agent} not accepted yet${NC}\n"
    ALL_ACCEPTED=false
  fi
done

if $ALL_ACCEPTED; then
  printf "\n${GREEN}${BOLD}✓ All agents deployed and accepted.${NC}\n\n"
else
  printf "\n${YELLOW}Some agents not yet accepted. Check: kubectl describe agent <name> -n kagent${NC}\n\n"
fi
