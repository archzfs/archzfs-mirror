# ArchZFS Mirror Agent Instructions

## Status and Scope

- `main` is currently a scaffold: it has no sync implementation, CI workflow,
  or established developer commands. Derive commands from the active branch;
  do not assume proposed files are present.
- Tier 1/Tier 2 tooling is proposed in
  [archzfs-mirror PR #1](https://github.com/archzfs/archzfs-mirror/pull/1).
  It is unfinished and not deployed. The public University-hosted mirror being
  online does not imply that this tooling refreshes it automatically.
- This repository owns reusable GitHub-Releases-to-mirror synchronization. It
  does not build, sign, or publish ArchZFS packages; that production path belongs
  to `archzfs/archzfs`.
- Before changing source-channel assumptions, trust, publication interaction, or
  public mirror behavior, review the current `archzfs/archzfs` architecture and
  roadmap. Roadmap items marked proposed, priority, or design needed are not
  deployed behavior.

## Upstream and Trust Model

- Treat fixed release names such as `experimental`, `failover`, and `testing` as
  mutable channels, not immutable versions. Their tags may be moved, and
  `experimental` may be transiently absent during delete-then-rename promotion.
- Keep the upstream repository and channels configurable. Do not encode the
  current `experimental` name as a permanent policy or mirror `_experimental`
  as an end-user channel without a reviewed protocol.
- Preserve the last complete usable mirror generation when upstream discovery,
  download, or verification is incomplete, transient, ambiguous, or fails. An
  empty API result must not become mass deletion.
- The roadmap requires verification of the signed Pacman repository database
  and detached package signatures before assets become visible. Filenames,
  timestamps, GitHub metadata, and tag commits are not sufficient provenance.
- Mirror operation needs public trust material only. Never copy, request, or
  store ArchZFS production private signing material here or on a mirror host.

## Synchronization Safety

- Preserve staging, single-writer locking, managed deletion, API-limit handling,
  and archive safety. Promote only a complete verified generation; failure must
  leave the previous usable generation available.
- Canonicalize and validate every managed destination before recursive removal
  or rsync `--delete`. Refuse empty, root-like, unexpected, or symlink-escaped
  paths, and limit pruning to explicitly recorded managed content.
- Do not run live synchronization, deployment, cleanup, retention, recovery, or
  remote rsync commands without explicit authorization and review of paths,
  mounts, ownership, credentials, locks, and configuration. Test destructive
  paths only in isolated temporary roots with synthetic or mocked inputs.
- Locks, state files, staging trees, downloaded assets, archives, API caches,
  logs, and host configuration are runtime data, not repository source. Keep
  credentials and production package sets out of fixtures and Git.
- Deployment, recovery, monitoring, retention, and trust procedures remain
  required roadmap work. Do not infer production policy from examples or the
  contents left by a previous run.

## Branch-Aware Validation

- Follow the active branch's executable CI and scripts over README prose or this
  conditional summary. On `main`, there are currently no repository checks.
- When the proposed `scripts/` and `tests/` files are present, match its current
  CI order:

  ```sh
  bash -n scripts/archzfs-tier1-sync.sh
  bash -n scripts/archzfs-tier2-sync.sh
  bash -n tests/run-tests.sh
  bash tests/run-tests.sh
  ```

- That proposed harness mocks `gh` and `rsync`; passing it does not verify live
  GitHub access, authentication, networking, rsync interoperability, systemd
  deployment, or package signatures.
- For branches containing the proposed files, supplement CI with:

  ```sh
  shellcheck scripts/archzfs-tier1-sync.sh scripts/archzfs-tier2-sync.sh tests/run-tests.sh
  shfmt -d -i 2 -ci scripts tests
  actionlint
  git diff --check
  ```

- Run `zizmor --offline .github/workflows` as a workflow security review when
  workflows change. Treat findings as review input until the repository adopts
  an explicit policy such as requiring action references pinned to commit SHAs.

## Proposed Implementation Notes

These notes apply only on branches where the corresponding PR #1 files exist;
recheck them against the active scripts rather than treating them as approved
design:

- Config files are sourced as Bash code. Preserve array-valued settings as
  arrays and never source an untrusted config.
- Tier 1 pruning is state-based and must remain limited to releases recorded in
  the prior managed-state file. Complete all requested downloads before pruning
  stale releases or replacing that state file.
- Tier 2 normalizes source and destination with trailing slashes. A configured
  `RSYNC_OPTS` array replaces the defaults rather than extending them; retain
  delayed deletion/update and safe-link options deliberately when overriding it.
- The systemd templates invoke installed extensionless script names, not the
  repository's `.sh` paths. Preserve executable mode on `scripts/*.sh` and check
  install paths against `ExecStart` when changing either side.
