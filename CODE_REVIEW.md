# Code Review Report

**Project:** RollDev (`roll` CLI) · **Reviewed:** 2026-12-18 · **Version reviewed:** 0.8.7

**Status:** resolved. The review held sixteen behaviour findings (2 High, 9 Medium, 5 Low). Fifteen
were fixed in the change that also fixed README findings M13 (`roll` start-up cost) and M14 (macOS
`env up` rebuilding the Mutagen sync); [CHANGELOG.md](CHANGELOG.md) describes each fix. Finding #5
did not reproduce and is recorded in the README under
[Audited and clean](README.md#audited-and-clean). The finding texts are in the git history of this
file.

New defects found while fixing these are in the README under
[Known issues & improvement points](README.md#known-issues--improvement-points) (M15 onwards). Keep
the numbers below as they are: the README and the changelog refer to them.

| # | Impact | Finding | Outcome |
|---|---|---|---|
| 1 | High | `restore --force` deleted the existing volume before the archive was known to extract | Fixed: restores into a temporary volume and replaces the old one only after a full extract; the passphrase is checked before anything is stopped |
| 2 | High | The local root CA was trusted system-wide without name constraints, and its key was not permission-hardened | Fixed: `.test`-only name constraint, key 0600, existing installs migrated on the first interactive `roll svc` or with `roll install --regenerate-ca` |
| 3 | Medium | A second config load in one process replaced pinned versions with the legacy defaults | Fixed: a repeat load is a no-op; `resetRollConfig` before a deliberate reload |
| 4 | Medium | A symlinked `.env.roll` was resolved against the working directory | Fixed |
| 5 | Medium | SSH agent forwarding broken on Linux for uids other than 1000, and on WSL | Did not reproduce: the php-fpm entrypoint proxies the socket for other uids |
| 6 | Medium | `roll duplicate` accepted names the config loader rejects | Fixed: one shared `isValidEnvName` |
| 7 | Medium | `xz` and `lz4` backup compression could not work in the helper container | Fixed: compression runs on the host; helper image pinned |
| 8 | Medium | The backup passphrase was passed on the command line | Fixed: `--passphrase-fd`, `ROLL_BACKUP_PASSPHRASE` |
| 9 | Medium | `duplicate` rewrote every store's base URL to one value and waited with fixed sleeps | Fixed: per-scope host replacement, readiness loop |
| 10 | Medium | `roll env up` re-invoked `roll` by bare name a dozen times | Fixed with M13 and M14 |
| 11 | Medium | No automated check covered the config loader or the backup/restore round trip | Fixed: config-loader smoke checks; opt-in round-trip workflow |
| 12 | Low | `roll env up` for the `local` type ended with a non-zero exit on macOS | Fixed |
| 13 | Low | Restore failures ended the CLI without the intended message | Fixed |
| 14 | Low | The `cp` fallback in `duplicate` copied the parent directory on bash 3.2 | Fixed: tar fallback with the rsync exclusions |
| 15 | Low | Restore signed a second certificate literally named `*.<domain>` | Fixed |
| 16 | Low | `roll db` evaluated container environment values as shell code | Fixed: read as data, password via `MYSQL_PWD` |
