#!/usr/bin/env bash
set -euo pipefail

mkdir -p /storage/download /storage/.aria2 "${RCLONE_QUEUE_DIR:-/storage/.queue}"
touch /storage/.aria2/aria2.session

args=(--conf-path=/config/aria2.conf)
if [[ -n "${ARIA2_RPC_SECRET:-}" ]]; then
  args+=("--rpc-secret=${ARIA2_RPC_SECRET}")
fi

exec aria2c "${args[@]}" "$@"
