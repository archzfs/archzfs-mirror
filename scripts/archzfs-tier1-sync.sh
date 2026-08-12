#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
DEFAULT_CONFIG="/etc/archzfs-mirror/tier1.conf"
CONFIG_FILE="${1:-$DEFAULT_CONFIG}"

if [[ ! -r "$CONFIG_FILE" ]]; then
  printf '%s: config file not readable: %s\n' "$SCRIPT_NAME" "$CONFIG_FILE" >&2
  exit 1
fi

# shellcheck source=/dev/null
source "$CONFIG_FILE"

: "${MIRROR_ROOT:?MIRROR_ROOT is required in config}"
GH_REPO="${GH_REPO:-archzfs/archzfs}"
AUTO_DISCOVER_RELEASES="${AUTO_DISCOVER_RELEASES:-1}"

if [[ -v RELEASES ]]; then
  RELEASES=("${RELEASES[@]}")
else
  RELEASES=()
fi

if [[ -v IGNORE_RELEASES ]]; then
  IGNORE_RELEASES=("${IGNORE_RELEASES[@]}")
else
  IGNORE_RELEASES=()
fi

if [[ -v GH_DOWNLOAD_OPTS ]]; then
  GH_DOWNLOAD_OPTS=("${GH_DOWNLOAD_OPTS[@]}")
else
  GH_DOWNLOAD_OPTS=()
fi

LOCK_FILE="${LOCK_FILE:-$MIRROR_ROOT/.archzfs-tier1.lock}"
STATE_FILE="${STATE_FILE:-$MIRROR_ROOT/.archzfs-tier1-managed-releases}"
WORK_DIR="${WORK_DIR:-$MIRROR_ROOT/.archzfs-tier1-work}"
ARCHIVE_ROOT="${ARCHIVE_ROOT:-$MIRROR_ROOT/archive}"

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

contains() {
  local needle="$1"
  shift
  local item
  for item in "$@"; do
    [[ "$item" == "$needle" ]] && return 0
  done
  return 1
}

should_archive_file() {
  local filename="$1"
  [[ "$filename" == *.pkg.tar* ]]
}

archive_removed_files() {
  local old_dir="$1"
  local new_dir="$2"
  local release="$3"
  local archive_dir="$ARCHIVE_ROOT/$release"
  local old_path
  local name

  mkdir -p "$archive_dir"

  shopt -s nullglob
  for old_path in "$old_dir"/*; do
    [[ -f "$old_path" ]] || continue
    name="${old_path##*/}"

    if [[ -e "$new_dir/$name" ]]; then
      continue
    fi

    if ! should_archive_file "$name"; then
      continue
    fi

    mv -f "$old_path" "$archive_dir/$name"
  done
  shopt -u nullglob
}

archive_all_package_files() {
  local old_dir="$1"
  local release="$2"
  local archive_dir="$ARCHIVE_ROOT/$release"
  local old_path
  local name

  mkdir -p "$archive_dir"

  shopt -s nullglob
  for old_path in "$old_dir"/*; do
    [[ -f "$old_path" ]] || continue
    name="${old_path##*/}"

    if ! should_archive_file "$name"; then
      continue
    fi

    mv -f "$old_path" "$archive_dir/$name"
  done
  shopt -u nullglob
}

require_cmd gh
require_cmd flock
require_cmd sort
require_cmd comm
require_cmd mktemp

mkdir -p "$MIRROR_ROOT" "$WORK_DIR" "$ARCHIVE_ROOT"

exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  log "another sync is already running (lock: $LOCK_FILE)"
  exit 1
fi

if ! gh auth status -h github.com >/dev/null 2>&1; then
  printf '%s: gh is not authenticated for github.com\n' "$SCRIPT_NAME" >&2
  printf '%s: run `gh auth login` or provide GH_TOKEN in the environment\n' "$SCRIPT_NAME" >&2
  exit 1
fi

resolve_releases() {
  local discovered=()
  local item

  if [[ "$AUTO_DISCOVER_RELEASES" == "1" || ${#RELEASES[@]} -eq 0 ]]; then
    mapfile -t discovered < <(
      gh api --paginate "repos/$GH_REPO/releases?per_page=100" \
        --jq '.[] | select(.draft | not) | .tag_name' | sort -u
    )
  fi

  if [[ ${#RELEASES[@]} -gt 0 ]]; then
    for item in "${RELEASES[@]}"; do
      [[ -n "$item" ]] && printf '%s\n' "$item"
    done | sort -u
  else
    for item in "${discovered[@]}"; do
      [[ -n "$item" ]] && printf '%s\n' "$item"
    done | sort -u
  fi
}

mapfile -t ALL_RELEASES < <(resolve_releases)

if [[ ${#ALL_RELEASES[@]} -eq 0 ]]; then
  log "no releases to sync"
  exit 0
fi

SYNC_RELEASES=()
for rel in "${ALL_RELEASES[@]}"; do
  if contains "$rel" "${IGNORE_RELEASES[@]}"; then
    log "ignoring release: $rel"
    continue
  fi
  SYNC_RELEASES+=("$rel")
done

if [[ ${#SYNC_RELEASES[@]} -eq 0 ]]; then
  log "all releases are ignored; nothing to sync"
  exit 0
fi

tmp_list_file="$(mktemp "$WORK_DIR/releases.XXXXXX")"
printf '%s\n' "${SYNC_RELEASES[@]}" | sort -u >"$tmp_list_file"

download_failed=0

for rel in "${SYNC_RELEASES[@]}"; do
  if [[ "$rel" == */* || "$rel" == ".." || "$rel" == *".."* ]]; then
    printf '%s: invalid release tag for local directory: %s\n' "$SCRIPT_NAME" "$rel" >&2
    rm -f "$tmp_list_file"
    exit 1
  fi

  target_dir="$MIRROR_ROOT/$rel"

  if [[ "$target_dir" == "$ARCHIVE_ROOT" ]]; then
    printf '%s: release tag conflicts with archive directory: %s\n' "$SCRIPT_NAME" "$rel" >&2
    rm -f "$tmp_list_file"
    exit 1
  fi

  stage_dir="$(mktemp -d "$WORK_DIR/$rel.XXXXXX")"

  log "downloading release: $rel"
  if ! gh release download "$rel" -R "$GH_REPO" --dir "$stage_dir" "${GH_DOWNLOAD_OPTS[@]}"; then
    printf '%s: failed downloading release %s\n' "$SCRIPT_NAME" "$rel" >&2
    rm -rf "$stage_dir"
    download_failed=1
    break
  fi

  if [[ -d "$target_dir" ]]; then
    backup_dir="${target_dir}.old.$$"
    mv "$target_dir" "$backup_dir"
    mv "$stage_dir" "$target_dir"
    archive_removed_files "$backup_dir" "$target_dir" "$rel"
    rm -rf "$backup_dir"
  else
    mv "$stage_dir" "$target_dir"
  fi
done

if [[ "$download_failed" -ne 0 ]]; then
  rm -f "$tmp_list_file"
  exit 1
fi

if [[ -f "$STATE_FILE" ]]; then
  old_list_file="$(mktemp "$WORK_DIR/old.XXXXXX")"
  sort -u "$STATE_FILE" >"$old_list_file"

  mapfile -t to_delete < <(comm -23 "$old_list_file" "$tmp_list_file")
  for rel in "${to_delete[@]}"; do
    [[ -z "$rel" ]] && continue
    dir="$MIRROR_ROOT/$rel"
    if [[ -d "$dir" ]]; then
      log "pruning stale release directory: $rel"
      archive_all_package_files "$dir" "$rel"
      rm -rf "$dir"
    fi
  done

  rm -f "$old_list_file"
fi

mv "$tmp_list_file" "$STATE_FILE"
log "sync completed (${#SYNC_RELEASES[@]} releases)"
