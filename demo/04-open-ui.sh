#!/usr/bin/env bash
set -euo pipefail

# Kagent SRE Fleet — Open UI
# Port-forwards the kagent web UI and opens it in the browser.

CYAN='\033[0;36m'  GREEN='\033[0;32m'
BOLD='\033[1m'     NC='\033[0m'

UI_PORT=${KAGENT_UI_PORT:-3000}

printf "${CYAN}${BOLD}── Opening kagent UI ──${NC}\n\n"
printf "Port-forwarding kagent-ui → http://localhost:${UI_PORT}\n"
printf "Press ${BOLD}Ctrl+C${NC} to stop.\n\n"

kubectl port-forward -n kagent svc/kagent-ui "${UI_PORT}:8080" &
PF_PID=$!
sleep 2

if kill -0 "$PF_PID" 2>/dev/null; then
  printf "${GREEN}✓ UI available at http://localhost:${UI_PORT}${NC}\n\n"
  open "http://localhost:${UI_PORT}" 2>/dev/null || true
  wait "$PF_PID"
else
  printf "Port-forward failed. Check pod status with ./demo/00-status.sh\n"
  exit 1
fi
