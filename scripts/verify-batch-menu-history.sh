#!/bin/bash
# Retained offline verification batch for F111 (menu + aliases) and F112
# (history isolated logs). Thin wrapper over verify-batch-menu-history.py;
# keeps the same isolated-HOME, no-network, no-write-action guarantees.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${1:-$ROOT/scripts/.verify-batch-menu-history}"
mkdir -p "$OUT_DIR"

exec python3 -B "$SCRIPT_DIR/verify-batch-menu-history.py" "$OUT_DIR" "$ROOT"
