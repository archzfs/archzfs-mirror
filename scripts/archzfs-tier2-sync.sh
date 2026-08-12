#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
DEFAULT_CONFIG="/etc/archzfs-mirror/tier2.conf"
CONFIG_FILE="${1:-$DEFAULT_CONFIG}"

if [[ ! -r "$CONFIG_FILE" ]]; then
  printf '%s: config file not readable: %s\n' "$SCRIPT_NAME" "$CONFIG_FILE" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$CONFIG_FILE"

: "${MIRROR_ROOT:?MIRROR_ROOT is required in config}"
: "${RSYNC_SOURCE:?RSYNC_SOURCE is required in config}"
SYNC_ARCHIVE="${SYNC_ARCHIVE:-1}"

if [[ -v RSYNC_OPTS ]]; then
  RSYNC_OPTS=("${RSYNC_OPTS[@]}")
else
  RSYNC_OPTS=(
    --archive
    --hard-links
    --delete-delay
    --delay-updates
    --safe-links
    --timeout=600
    --contimeout=30
    --human-readable
  )
fi

LOCK_FILE="${LOCK_FILE:-$MIRROR_ROOT/.archzfs-tier2.lock}"

log() {
  printf '[%s] %s\n' "$SCRIPT_NAME" "$*"
}

require_cmd() {
  local cmd="$1"
  if ! command -v "$cmd" >/dev/null 2>&1; then
    printf '%s: required command not found: %s\n' "$SCRIPT_NAME" "$cmd" >&2
    exit 1
  fi
}

require_cmd rsync
require_cmd flock

if [[ "$SYNC_ARCHIVE" != "1" && "$SYNC_ARCHIVE" != "0" ]]; then
  printf '%s: SYNC_ARCHIVE must be 0 or 1\n' "$SCRIPT_NAME" >&2
  exit 1
fi

mkdir -p "$MIRROR_ROOT"

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "another sync is already running (lock: $LOCK_FILE)"
  exit 1
fi

dest="$MIRROR_ROOT/"
src="$RSYNC_SOURCE"
if [[ "$src" != */ ]]; then
  src="$src/"
fi

if [[ "$SYNC_ARCHIVE" == "0" ]]; then
  RSYNC_OPTS+=(--exclude=/archive/)
fi

log "syncing from $src to $dest"
rsync "${RSYNC_OPTS[@]}" "$src" "$dest"
log "sync completed"
