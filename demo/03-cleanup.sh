#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Cleanup
# Removes the test workload namespace so the demo can be re-run cleanly.

CYAN='\033[0;36m'  GREEN='\033[0;32m'  YELLOW='\033[1;33m'
BOLD='\033[1m'     NC='\033[0m'

printf "${CYAN}${BOLD}── Cleaning up demo resources ──${NC}\n\n"

if kubectl get namespace test-app &>/dev/null; then
  kubectl delete namespace test-app --wait=false
  printf "${GREEN}✓ Namespace test-app deleted${NC}\n"
else
  printf "${YELLOW}Namespace test-app does not exist, nothing to clean up.${NC}\n"
fi

printf "\n${GREEN}${BOLD}Cleanup complete. Re-run ${NC}${BOLD}./demo/01-break-app.sh${NC}${GREEN}${BOLD} to start a fresh demo.${NC}\n\n"
