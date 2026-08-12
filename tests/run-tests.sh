#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

TIER1_SCRIPT="$REPO_ROOT/scripts/archzfs-tier1-sync.sh"
TIER2_SCRIPT="$REPO_ROOT/scripts/archzfs-tier2-sync.sh"

TMP_DIRS=()

register_tmp_dir() {
  local tmp
  tmp="$(mktemp -d)"
  TMP_DIRS+=("$tmp")
  printf '%s\n' "$tmp"
}

cleanup_tmp_dirs() {
  local tmp
  for tmp in "${TMP_DIRS[@]:-}"; do
    if [[ -n "$tmp" && -d "$tmp" ]]; then
      rm -rf "$tmp"
    fi
  done
}

trap cleanup_tmp_dirs EXIT

pass() {
  printf 'PASS: %s\n' "$1"
}

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_file_exists() {
  local path="$1"
  local message="$2"
  [[ -f "$path" ]] || fail "$message (missing: $path)"
}

assert_file_missing() {
  local path="$1"
  local message="$2"
  [[ ! -e "$path" ]] || fail "$message (unexpected: $path)"
}

assert_dir_missing() {
  local path="$1"
  local message="$2"
  [[ ! -d "$path" ]] || fail "$message (unexpected dir: $path)"
}

assert_contains() {
  local file="$1"
  local expected="$2"
  local message="$3"
  if ! grep -Fq -- "$expected" "$file"; then
    fail "$message (expected '$expected' in $file)"
  fi
}

assert_not_contains() {
  local file="$1"
  local expected="$2"
  local message="$3"
  if grep -Fq -- "$expected" "$file"; then
    fail "$message (unexpected '$expected' in $file)"
  fi
}

create_mock_gh() {
  local bin_dir="$1"
  cat >"$bin_dir/gh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "auth" && "${2:-}" == "status" ]]; then
  exit 0
fi

if [[ "${1:-}" == "api" ]]; then
  if [[ -n "${MOCK_GH_RELEASES:-}" ]]; then
    printf '%s\n' ${MOCK_GH_RELEASES}
  fi
  exit 0
fi

if [[ "${1:-}" == "release" && "${2:-}" == "download" ]]; then
  tag="${3:-}"
  shift 3

  target_dir=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --dir)
        target_dir="${2:-}"
        shift 2
        ;;
      *)
        shift
        ;;
    esac
  done

  if [[ -z "$target_dir" ]]; then
    echo "mock gh: missing --dir" >&2
    exit 1
  fi

  src_dir="${MOCK_GH_FIXTURES:?missing MOCK_GH_FIXTURES}/$tag"
  if [[ ! -d "$src_dir" ]]; then
    echo "mock gh: missing fixture for tag $tag" >&2
    exit 1
  fi

  cp -a "$src_dir"/. "$target_dir"/
  exit 0
fi

echo "mock gh: unsupported command: $*" >&2
exit 1
EOF
  chmod +x "$bin_dir/gh"
}

create_mock_rsync() {
  local bin_dir="$1"
  cat >"$bin_dir/rsync" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >>"${MOCK_RSYNC_LOG:?missing MOCK_RSYNC_LOG}"
exit 0
EOF
  chmod +x "$bin_dir/rsync"
}

test_tier1_archives_removed_packages_on_update() {
  local tmp
  tmp="$(register_tmp_dir)"

  mkdir -p "$tmp/bin" "$tmp/fixtures-v1/experimental" "$tmp/fixtures-v2/experimental" "$tmp/mirror"
  create_mock_gh "$tmp/bin"

  : >"$tmp/fixtures-v1/experimental/archzfs.db"
  : >"$tmp/fixtures-v1/experimental/oldpkg-1-1-x86_64.pkg.tar.zst"
  : >"$tmp/fixtures-v1/experimental/oldpkg-1-1-x86_64.pkg.tar.zst.sig"
  : >"$tmp/fixtures-v1/experimental/obsolete-metadata"

  : >"$tmp/fixtures-v2/experimental/archzfs.db"
  : >"$tmp/fixtures-v2/experimental/newpkg-2-1-x86_64.pkg.tar.zst"
  : >"$tmp/fixtures-v2/experimental/newpkg-2-1-x86_64.pkg.tar.zst.sig"

  cat >"$tmp/tier1.conf" <<EOF
MIRROR_ROOT="$tmp/mirror"
GH_REPO="archzfs/archzfs"
AUTO_DISCOVER_RELEASES=1
IGNORE_RELEASES=()
RELEASES=()
EOF

  PATH="$tmp/bin:$PATH" MOCK_GH_RELEASES="experimental" MOCK_GH_FIXTURES="$tmp/fixtures-v1" \
    "$TIER1_SCRIPT" "$tmp/tier1.conf"

  PATH="$tmp/bin:$PATH" MOCK_GH_RELEASES="experimental" MOCK_GH_FIXTURES="$tmp/fixtures-v2" \
    "$TIER1_SCRIPT" "$tmp/tier1.conf"

  assert_file_exists "$tmp/mirror/archive/experimental/oldpkg-1-1-x86_64.pkg.tar.zst" \
    "old package should be archived"
  assert_file_exists "$tmp/mirror/archive/experimental/oldpkg-1-1-x86_64.pkg.tar.zst.sig" \
    "old package signature should be archived"
  assert_file_missing "$tmp/mirror/experimental/oldpkg-1-1-x86_64.pkg.tar.zst" \
    "old package should not remain in release directory"
  assert_file_exists "$tmp/mirror/experimental/newpkg-2-1-x86_64.pkg.tar.zst" \
    "new package should exist in release directory"
  assert_file_missing "$tmp/mirror/archive/experimental/obsolete-metadata" \
    "non-package files should not be archived"

  pass "tier1 archives removed package files on update"
}

test_tier1_archives_packages_before_pruning_release() {
  local tmp
  tmp="$(register_tmp_dir)"

  mkdir -p "$tmp/bin" "$tmp/fixtures-v1/experimental" "$tmp/fixtures-v1/testing" "$tmp/fixtures-v2/experimental" "$tmp/mirror"
  create_mock_gh "$tmp/bin"

  : >"$tmp/fixtures-v1/experimental/exp-1-1-x86_64.pkg.tar.zst"
  : >"$tmp/fixtures-v1/testing/test-1-1-x86_64.pkg.tar.zst"

  : >"$tmp/fixtures-v2/experimental/exp-2-1-x86_64.pkg.tar.zst"

  cat >"$tmp/tier1.conf" <<EOF
MIRROR_ROOT="$tmp/mirror"
AUTO_DISCOVER_RELEASES=1
IGNORE_RELEASES=()
RELEASES=()
EOF

  PATH="$tmp/bin:$PATH" MOCK_GH_RELEASES=$'experimental\ntesting' MOCK_GH_FIXTURES="$tmp/fixtures-v1" \
    "$TIER1_SCRIPT" "$tmp/tier1.conf"

  PATH="$tmp/bin:$PATH" MOCK_GH_RELEASES="experimental" MOCK_GH_FIXTURES="$tmp/fixtures-v2" \
    "$TIER1_SCRIPT" "$tmp/tier1.conf"

  assert_dir_missing "$tmp/mirror/testing" "stale release directory should be removed"
  assert_file_exists "$tmp/mirror/archive/testing/test-1-1-x86_64.pkg.tar.zst" \
    "stale release package should be archived before pruning"

  pass "tier1 archives stale release packages before prune"
}

test_tier2_archive_toggle() {
  local tmp
  tmp="$(register_tmp_dir)"

  mkdir -p "$tmp/bin" "$tmp/mirror"
  create_mock_rsync "$tmp/bin"
  : >"$tmp/rsync.log"

  cat >"$tmp/tier2-off.conf" <<EOF
MIRROR_ROOT="$tmp/mirror"
RSYNC_SOURCE="mirrors.uni-plovdiv.net::archzfs"
SYNC_ARCHIVE=0
EOF

  PATH="$tmp/bin:$PATH" MOCK_RSYNC_LOG="$tmp/rsync.log" "$TIER2_SCRIPT" "$tmp/tier2-off.conf"
  assert_contains "$tmp/rsync.log" "--exclude=/archive/" "tier2 should exclude archive when disabled"

  : >"$tmp/rsync.log"
  cat >"$tmp/tier2-on.conf" <<EOF
MIRROR_ROOT="$tmp/mirror"
RSYNC_SOURCE="mirrors.uni-plovdiv.net::archzfs"
SYNC_ARCHIVE=1
EOF

  PATH="$tmp/bin:$PATH" MOCK_RSYNC_LOG="$tmp/rsync.log" "$TIER2_SCRIPT" "$tmp/tier2-on.conf"
  assert_not_contains "$tmp/rsync.log" "--exclude=/archive/" "tier2 should sync archive when enabled"

  pass "tier2 archive toggle works"
}

main() {
  test_tier1_archives_removed_packages_on_update
  test_tier1_archives_packages_before_pruning_release
  test_tier2_archive_toggle
  printf 'All tests passed.\n'
}

main "$@"
