#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Deploy Broken Workload
# Creates an intentionally broken deployment for the agents to diagnose and fix.
# Bugs:  1) nginx:nonexistent-tag  →  ImagePullBackOff
#        2) references missing ConfigMap "app-config"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

RED='\033[0;31m'  CYAN='\033[0;36m'  YELLOW='\033[1;33m'
BOLD='\033[1m'    NC='\033[0m'

printf "${CYAN}${BOLD}── Deploying broken workload ──${NC}\n\n"

kubectl create namespace test-app --dry-run=client -o yaml | kubectl apply -f -

kubectl apply -f "$REPO_ROOT/broken-workload.yaml"

printf "\n${YELLOW}Waiting for pod to enter error state...${NC}\n"
sleep 5

printf "\n${RED}${BOLD}── Current state (should be failing) ──${NC}\n\n"
kubectl get deploy,pods -n test-app
printf "\n"
kubectl get events -n test-app --sort-by='.lastTimestamp' | tail -10

printf "\n${CYAN}${BOLD}Broken workload deployed.${NC}\n"
printf "Run ${BOLD}./demo/02-investigate.sh${NC} to send the alert to your SRE agents.\n\n"
