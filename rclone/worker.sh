#!/usr/bin/env bash
set -euo pipefail

QUEUE_DIR="${RCLONE_QUEUE_DIR:-/storage/.queue}"
FAILED_DIR="$QUEUE_DIR/failed"
COPIED_DIR="$QUEUE_DIR/copied"
DOWNLOAD_DIR="${DOWNLOAD_DIR:-/storage/download}"
DOWNLOAD_DIR="${DOWNLOAD_DIR%/}"
REMOTE="${RCLONE_REMOTE:-gdrive:}"

if [[ "$REMOTE" == *:* ]]; then
  REMOTE_NAME="${REMOTE%%:*}"
  REMOTE_BASE_PATH="${REMOTE#*:}"
else
  REMOTE_NAME="$REMOTE"
  REMOTE_BASE_PATH=""
fi

REMOTE_BASE_PATH="${REMOTE_BASE_PATH#/}"
REMOTE_BASE_PATH="${REMOTE_BASE_PATH%/}"

PREFIX="${RCLONE_PREFIX:-}"
PREFIX="${PREFIX#/}"
PREFIX="${PREFIX%/}"

DEST_PATH=""
if [[ -n "$REMOTE_BASE_PATH" && -n "$PREFIX" ]]; then
  DEST_PATH="${REMOTE_BASE_PATH}/${PREFIX}"
elif [[ -n "$REMOTE_BASE_PATH" ]]; then
  DEST_PATH="$REMOTE_BASE_PATH"
elif [[ -n "$PREFIX" ]]; then
  DEST_PATH="$PREFIX"
fi

if [[ -n "$DEST_PATH" ]]; then
  REMOTE_DEST_BASE="${REMOTE_NAME}:${DEST_PATH}"
else
  REMOTE_DEST_BASE="${REMOTE_NAME}:"
fi

setup_rclone_config() {
  local template_conf="${RCLONE_CONFIG:-/config/rclone/rclone.conf}"
  local runtime_conf="/tmp/rclone.conf"
  local remote_name="$REMOTE_NAME"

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
mkdir -p "$QUEUE_DIR" "$FAILED_DIR" "$COPIED_DIR"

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

prune_empty_parents() {
  local dir
  dir="$(dirname -- "$1")"
  while [[ "$dir" == "$DOWNLOAD_DIR/"* && "$dir" != "$DOWNLOAD_DIR" ]]; do
    rmdir "$dir" 2>/dev/null || break
    dir="$(dirname -- "$dir")"
  done
}

process_job() {
  local job_file="$1"
  local f1="" f2="" f3="" f4=""

  {
    IFS= read -r -d '' f1 || true
    IFS= read -r -d '' f2 || true
    IFS= read -r -d '' f3 || true
    IFS= read -r -d '' f4 || true
  } < "$job_file"

  local action gid num_files first_file
  if [[ -n "$f4" ]]; then
    action="$f1"
    gid="$f2"
    num_files="$f3"
    first_file="$f4"
  else
    # Backwards compatibility with legacy 3-field job files
    action="finish"
    gid="$f1"
    num_files="$f2"
    first_file="$f3"
  fi

  if [[ "$action" != "copy" && "$action" != "finish" ]] \
    || [[ -z "$num_files" || ! "$num_files" =~ ^[0-9]+$ || "$num_files" -eq 0 || -z "$first_file" ]]; then
    echo "[$(date -Is)] Invalid job file, moving to failed: $job_file" >&2
    mv "$job_file" "$FAILED_DIR/"
    return 0
  fi

  if [[ "$first_file" != "$DOWNLOAD_DIR/"* ]]; then
    echo "[$(date -Is)] Path outside DOWNLOAD_DIR ($DOWNLOAD_DIR), moving job to failed: $first_file" >&2
    mv "$job_file" "$FAILED_DIR/"
    return 0
  fi

  local is_dir=0
  local target=""
  local remote_dest="$REMOTE_DEST_BASE"

  if [[ "$num_files" -eq 1 ]]; then
    target="$first_file"
    remote_dest="$REMOTE_DEST_BASE"
  else
    local rel_path="${first_file#"$DOWNLOAD_DIR"/}"
    local top_folder="${rel_path%%/*}"
    if [[ -z "$top_folder" || "$top_folder" == "." || "$top_folder" == ".." ]]; then
      echo "[$(date -Is)] Invalid top folder for multi-file job, moving to failed: $first_file" >&2
      mv "$job_file" "$FAILED_DIR/"
      return 0
    fi
    is_dir=1
    target="$DOWNLOAD_DIR/$top_folder"
    if [[ "$REMOTE_DEST_BASE" == *: ]]; then
      remote_dest="${REMOTE_DEST_BASE}${top_folder}"
    else
      remote_dest="${REMOTE_DEST_BASE}/${top_folder}"
    fi
  fi

  local marker=""
  if [[ -n "$gid" && "$gid" =~ ^[A-Za-z0-9_-]+$ ]]; then
    marker="$COPIED_DIR/$gid"
  fi

  # BT download already copied before seeding: delete local files now that seeding finished
  if [[ "$action" == "finish" && -n "$marker" && -f "$marker" ]]; then
    if [[ -e "$target" ]]; then
      echo "[$(date -Is)] Already copied (gid=$gid), deleting local target: $target"
      if [[ "$is_dir" -eq 1 ]]; then
        rm -rf -- "$target"
      else
        rm -f -- "$target"
        prune_empty_parents "$target"
      fi
    else
      echo "[$(date -Is)] Already copied (gid=$gid), local target already gone: $target"
    fi
    rm -f "$marker" "$job_file"
    echo "[$(date -Is)] Completed cleanup job (gid=$gid)"
    return 0
  fi

  # Otherwise upload: "copy" keeps local files for seeding; "finish" moves and deletes locally
  if [[ "$is_dir" -eq 1 && ! -d "$target" ]] || [[ "$is_dir" -eq 0 && ! -e "$target" ]]; then
    echo "[$(date -Is)] Skipping missing target (action=$action, gid=$gid): $target" >&2
    rm -f "$job_file"
    return 0
  fi

  local rclone_cmd="move"
  local extra_flags=()
  if [[ "$action" == "copy" ]]; then
    rclone_cmd="copy"
  elif [[ "$is_dir" -eq 1 ]]; then
    extra_flags+=(--delete-empty-src-dirs)
  fi

  local transfers=2
  if [[ "$is_dir" -eq 1 ]]; then
    transfers=4
  fi

  echo "[$(date -Is)] Running rclone $rclone_cmd (gid=$gid): $target -> $remote_dest"
  local rc=0
  rclone "$rclone_cmd" "$target" "$remote_dest" \
    --drive-chunk-size=64M \
    --transfers="$transfers" \
    --drive-stop-on-upload-limit \
    --exclude='*.aria2' \
    --log-level=INFO \
    "${extra_flags[@]}" || rc=$?

  if [[ "$rc" -eq 0 ]]; then
    if [[ "$action" == "copy" ]]; then
      if [[ -n "$marker" ]]; then
        touch "$marker"
      fi
      echo "[$(date -Is)] Completed copy job (gid=$gid); local files kept for seeding"
    else
      if [[ "$is_dir" -eq 1 ]]; then
        rmdir "$target" 2>/dev/null || true
      else
        prune_empty_parents "$target"
      fi
      echo "[$(date -Is)] Completed move job (gid=$gid)"
    fi
    rm -f "$job_file"
  else
    echo "[$(date -Is)] Upload failed (action=$action, rc=$rc, gid=$gid), moving job to failed: $job_file" >&2
    mv "$job_file" "$FAILED_DIR/"
  fi
}

echo "[$(date -Is)] rclone worker started (queue=$QUEUE_DIR, downloads=$DOWNLOAD_DIR, dest=$REMOTE_DEST_BASE)"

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
