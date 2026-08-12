# archzfs-mirror
Scripts for ArchZFS mirrors automation.

This repository provides two one-shot Bash scripts:

- `scripts/archzfs-tier1-sync.sh`: sync from GitHub releases (Tier 0) to a local Tier 1 mirror.
- `scripts/archzfs-tier2-sync.sh`: sync from a Tier 1 mirror over rsync to a local Tier 2 mirror.

Both scripts are designed to be run periodically via systemd timers.

## Mirror layout

For a mirror root like `/srv/mirrors/archzfs`, the scripts manage content like:

```text
/srv/mirrors/archzfs/
  experimental/
    archzfs.db
    archzfs.db.sig
    ...
  testing/
    ...
  archive/
    experimental/
      ...
  ...
```

The mirror root path is configurable.

## Tier 1 script

`scripts/archzfs-tier1-sync.sh` does the following:

- validates `gh` authentication (non-interactive friendly: `GH_TOKEN` also works)
- resolves release tags either:
  - automatically from GitHub API (default), or
  - from a configured static list
- supports ignored release tags
- downloads each release to a staging dir and swaps it into place
- moves removed package files to a historic archive at `archive/<release>/`
- prunes release directories that were previously managed but are no longer present upstream

### Dependencies

- `bash`
- `gh` (GitHub CLI)
- standard coreutils (`sort`, `comm`, `mktemp`, `flock`)

### Configuration

Copy `config/tier1.conf.example` to your system (for example `/etc/archzfs-mirror/tier1.conf`) and adjust values.

## Tier 2 script

`scripts/archzfs-tier2-sync.sh` uses rsync from a Tier 1 source and keeps the local mirror in sync.

- uses safe rsync defaults (`--delete-delay`, `--delay-updates`)
- supports extra rsync options via config
- supports optional archive sync (`SYNC_ARCHIVE=0` skips `/archive`)
- uses a lock file to avoid overlapping runs

### Dependencies

- `bash`
- `rsync`
- `flock`

### Configuration

Copy `config/tier2.conf.example` to your system (for example `/etc/archzfs-mirror/tier2.conf`) and adjust values.

## Systemd units

Template units are provided in `systemd/`:

- `archzfs-tier1-sync.service`
- `archzfs-tier1-sync.timer`
- `archzfs-tier2-sync.service`
- `archzfs-tier2-sync.timer`

Install scripts and configs where you prefer, then adjust `ExecStart=` paths in the units.

## Example install layout

```text
/usr/local/bin/archzfs-tier1-sync
/usr/local/bin/archzfs-tier2-sync
/etc/archzfs-mirror/tier1.conf
/etc/archzfs-mirror/tier2.conf
```

## Notes

- Scripts are intentionally one-shot; periodic scheduling is delegated to timers/cron.
- Tier 1 sync only prunes directories it previously managed (via a state file), so unrelated directories under the mirror root are left untouched.
- Tier 1 archive behavior targets package artifacts (`*.pkg.tar*`); repository metadata files are not archived.
- When a previously managed release disappears from upstream, its package artifacts are archived before the local release directory is removed.

## Testing

- Local test harness: `bash tests/run-tests.sh`
- CI: GitHub Actions workflow at `.github/workflows/ci.yml` runs shell syntax checks and the test harness on push and pull request.
