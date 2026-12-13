#!/usr/bin/env bash
# ai module post-install hook:
# 1. Restores missing Hermes Agent config from the repo (scripts/bin/hermes-dots restore).
#    Fills in only what is missing, so a live install is never overwritten.
# 2. Ensures Antigravity CLI's remote-control user service (antigravity-cli-daemon.service)
#    is registered and enabled at boot when ~/.local/bin/agy is present.
set -euo pipefail

SRC_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
bash "$SRC_DIR/bin/hermes-dots" restore

AGY_BIN="${HOME}/.local/bin/agy"
if [[ -x "$AGY_BIN" ]] && command -v systemctl >/dev/null 2>&1; then
  if systemctl --user show-environment >/dev/null 2>&1; then
    if ! systemctl --user is-enabled antigravity-cli-daemon.service >/dev/null 2>&1; then
      "$AGY_BIN" remote-control start --name "$(hostname -s)"
    fi
    if command -v pass >/dev/null 2>&1 && pass ls hay_agy_bot >/dev/null 2>&1 && ! systemctl --user is-enabled agy-tg-bridge.service >/dev/null 2>&1; then
      systemctl --user daemon-reload
      systemctl --user enable --now agy-tg-bridge.service
    fi
  fi
fi
