#!/bin/bash
# Offline acceptance batch for F114 (`mo completion` shell completion).
# Thin wrapper over verify-batch-completion.py; keeps the isolated-HOME,
# dry-run-only, no-network, no-write-action guarantees.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUT_DIR="${1:-$ROOT/scripts/.verify-batch-completion}"
mkdir -p "$OUT_DIR"

exec python3 -B "$SCRIPT_DIR/verify-batch-completion.py" "$OUT_DIR" "$ROOT"
