#!/usr/bin/env bash
set -euo pipefail

export RCLONE_ACTION="copy"
exec /config/on-complete.sh "$@"
