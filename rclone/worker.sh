#!/usr/bin/env bash
set -euo pipefail

QUEUE_DIR="${RCLONE_QUEUE_DIR:-/storage/.queue}"
FAILED_DIR="$QUEUE_DIR/failed"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-/storage/download}"
REMOTE="${RCLONE_REMOTE:-gdrive:}"

setup_rclone_config() {
  local template_conf="${RCLONE_CONFIG:-/config/rclone/rclone.conf}"
  local runtime_conf="/tmp/rclone.conf"
  local remote_name="${REMOTE%%:*}"

  if [[ ! -f "$template_conf" ]]; then
    echo "[$(date -Is)] Warning: rclone config not found at $template_conf" >&2
    return 0
  fi

  awk -v sec="[$remote_name]" '
    function emit_overrides() {
      if (ENVIRON["RCLONE_ROOT_FOLDER_ID"] != "") print "root_folder_id = " ENVIRON["RCLONE_ROOT_FOLDER_ID"]
      if (ENVIRON["RCLONE_CLIENT_ID"] != "") print "client_id = " ENVIRON["RCLONE_CLIENT_ID"]
      if (ENVIRON["RCLONE_CLIENT_SECRET"] != "") print "client_secret = " ENVIRON["RCLONE_CLIENT_SECRET"]
      if (ENVIRON["RCLONE_TOKEN"] != "") print "token = " ENVIRON["RCLONE_TOKEN"]
    }
    BEGIN { in_sec = 0; inserted = 0 }
    /^\[.*\]$/ {
      if (in_sec && !inserted) {
        emit_overrides()
        inserted = 1
      }
      in_sec = ($0 == sec)
      print
      next
    }
    in_sec && ENVIRON["RCLONE_ROOT_FOLDER_ID"] != "" && /^[[:space:]]*root_folder_id[[:space:]]*=/ { next }
    in_sec && ENVIRON["RCLONE_CLIENT_ID"] != "" && /^[[:space:]]*client_id[[:space:]]*=/ { next }
    in_sec && ENVIRON["RCLONE_CLIENT_SECRET"] != "" && /^[[:space:]]*client_secret[[:space:]]*=/ { next }
    in_sec && ENVIRON["RCLONE_TOKEN"] != "" && /^[[:space:]]*token[[:space:]]*=/ { next }
    { print }
    END {
      if (in_sec && !inserted) {
        emit_overrides()
      }
    }
  ' "$template_conf" > "$runtime_conf"

  chmod 600 "$runtime_conf"
  export RCLONE_CONFIG="$runtime_conf"
  unset RCLONE_ROOT_FOLDER_ID RCLONE_CLIENT_ID RCLONE_CLIENT_SECRET RCLONE_TOKEN
}

setup_rclone_config
mkdir -p "$QUEUE_DIR" "$FAILED_DIR"

STOP=0
INOTIFY_PID=""

cleanup() {
  echo "[$(date -Is)] Shutting down rclone worker..."
  STOP=1
  if [[ -n "$INOTIFY_PID" ]]; then
    kill "$INOTIFY_PID" 2>/dev/null || true
  fi
}

trap cleanup SIGTERM SIGINT

process_job() {
  local job_file="$1"
  local gid=""
  local num_files=""
  local first_file=""

  {
    IFS= read -r -d '' gid || true
    IFS= read -r -d '' num_files || true
    IFS= read -r -d '' first_file || true
  } < "$job_file"

  if [[ -z "$num_files" || ! "$num_files" =~ ^[0-9]+$ || "$num_files" -eq 0 || -z "$first_file" ]]; then
    echo "[$(date -Is)] Invalid job file, moving to failed: $job_file" >&2
    mv "$job_file" "$FAILED_DIR/"
    return 0
  fi

  local rc=0
  if [[ "$num_files" -eq 1 ]]; then
    if [[ ! -e "$first_file" ]]; then
      echo "[$(date -Is)] Skipping missing file (gid=$gid): $first_file" >&2
      rm -f "$job_file"
      return 0
    fi
    echo "[$(date -Is)] Moving file (gid=$gid): $first_file -> $REMOTE"
    rclone move "$first_file" "$REMOTE" \
      --drive-chunk-size=64M \
      --transfers=2 \
      --drive-stop-on-upload-limit \
      --log-level=INFO || rc=$?
  else
    if [[ "$first_file" != "$DOWNLOAD_DIR/"* ]]; then
      echo "[$(date -Is)] Path outside DOWNLOAD_DIR ($DOWNLOAD_DIR), moving job to failed: $first_file" >&2
      mv "$job_file" "$FAILED_DIR/"
      return 0
    fi

    local rel_path="${first_file#"$DOWNLOAD_DIR"/}"
    local top_folder="${rel_path%%/*}"
    local target_dir="$DOWNLOAD_DIR/$top_folder"

    if [[ -z "$top_folder" || ! -d "$target_dir" ]]; then
      echo "[$(date -Is)] Skipping missing folder (gid=$gid): $target_dir" >&2
      rm -f "$job_file"
      return 0
    fi

    echo "[$(date -Is)] Moving folder (gid=$gid): $target_dir -> ${REMOTE}${top_folder}"
    rclone move "$target_dir" "${REMOTE}${top_folder}" \
      --drive-chunk-size=64M \
      --transfers=4 \
      --drive-stop-on-upload-limit \
      --delete-empty-src-dirs \
      --log-level=INFO || rc=$?

    if [[ "$rc" -eq 0 ]]; then
      rmdir "$target_dir" 2>/dev/null || true
    fi
  fi

  if [[ "$rc" -eq 0 ]]; then
    echo "[$(date -Is)] Completed job (gid=$gid)"
    rm -f "$job_file"
  else
    echo "[$(date -Is)] Upload failed (rc=$rc, gid=$gid), moving job to failed: $job_file" >&2
    mv "$job_file" "$FAILED_DIR/"
  fi
}

echo "[$(date -Is)] rclone worker started (queue=$QUEUE_DIR, downloads=$DOWNLOAD_DIR, remote=$REMOTE)"

shopt -s nullglob
while [[ "$STOP" -eq 0 ]]; do
  jobs=("$QUEUE_DIR"/*.job)
  if (( ${#jobs[@]} > 0 )); then
    for job_file in "${jobs[@]}"; do
      [[ "$STOP" -eq 0 ]] || break
      [[ -f "$job_file" ]] || continue
      process_job "$job_file"
    done
    continue
  fi

  inotifywait -qq -e moved_to -e create -t 30 "$QUEUE_DIR" &
  INOTIFY_PID=$!
  wait "$INOTIFY_PID" 2>/dev/null || true
  INOTIFY_PID=""
done
