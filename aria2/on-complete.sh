#!/usr/bin/env bash
set -euo pipefail

ACTION="${RCLONE_ACTION:-finish}"
GID="${1:-}"
NUM_FILES="${2:-0}"
FIRST_FILE="${3:-}"
QUEUE_DIR="${RCLONE_QUEUE_DIR:-/storage/.queue}"

# Ignore empty completions or magnet .torrent metadata files
if [[ "$NUM_FILES" -eq 0 ]] || [[ "$NUM_FILES" -eq 1 && "$FIRST_FILE" == *.torrent ]]; then
  exit 0
fi

mkdir -p "$QUEUE_DIR"

# Write atomically so the rclone worker never reads a partial job file.
# Microsecond timestamp + action ordering ("copy" < "finish") preserves FIFO order.
TS="${EPOCHREALTIME:-$(date +%s)}"
TS="${TS/./}"
JOB_ID="${TS}-${GID:-nogid}-${ACTION}-$$"
TMP_FILE="$QUEUE_DIR/.tmp.${JOB_ID}"
JOB_FILE="$QUEUE_DIR/${JOB_ID}.job"

printf '%s\0%s\0%s\0%s\0' "$ACTION" "$GID" "$NUM_FILES" "$FIRST_FILE" > "$TMP_FILE"
mv "$TMP_FILE" "$JOB_FILE"
