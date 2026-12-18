# Backup and Restore

RollDev provides powerful backup and restore capabilities for your development environments. The system automatically detects enabled services and creates comprehensive backups with integrity verification, metadata tracking, and flexible restoration options.

> **Quick Reference**: See the [Backup & Restore Quick Reference](backup-restore-quick-reference.md) for a command cheat sheet.

## Overview

The backup and restore system supports:
- **Automatic Service Detection**: Detects all enabled services in your environment
- **Multiple Compression Formats**: gzip, xz, lz4, or no compression, compressed on the host
- **Encryption Support**: GPG encryption with passphrase protection
- **Progress Tracking**: Real-time progress indicators
- **Integrity Verification**: Automatic checksum generation and verification
- **Rich Metadata**: JSON metadata with environment and service information
- **Selective Operations**: Backup/restore specific services only
- **Legacy Compatibility**: Works with old backup formats

## Supported Services

The backup system automatically detects and supports:

| Service | Description | Volume Name |
|---------|-------------|-------------|
| Database | MySQL, MariaDB, PostgreSQL | `dbdata` |
| Redis | Redis cache | `redis` |
| Dragonfly | Dragonfly cache | `dragonfly` |
| Valkey | Valkey cache | `valkey` |
| Elasticsearch | Search engine | `esdata` |
| OpenSearch | Search engine | `osdata` |
| MongoDB | Document database | `mongodb` |
| RabbitMQ | Message queue | `rabbitmq` |
| Varnish | HTTP cache | `varnish` |

Valkey keeps its own `valkey` volume even though it runs as the `redis` service. A backup taken
while the project ran Redis contains `redis`, and restoring it after switching to Valkey writes the
`redis` volume, which Valkey does not read: the Valkey cache and sessions simply start empty.

## Backup Commands

### Basic Usage

```bash
# Backup all enabled services (default)
roll backup

# Backup all services explicitly
roll backup all

# Backup specific services
roll backup db                    # Database only
roll backup redis                 # Redis only
roll backup elasticsearch         # Elasticsearch only
roll backup mongodb               # MongoDB only
roll backup config                # Configuration files only
```

### Advanced Options

```bash
# Compression options
roll backup --compression=gzip    # Default compression
roll backup --compression=xz      # High compression (needs xz on the host)
roll backup --compression=lz4     # Fast compression (needs lz4 on the host)
roll backup --no-compression      # No compression

# Include additional data
roll backup --include-source      # Include source code
roll backup --include-logs        # Include log files (excluded by default)

# Encryption (see Encryption Support below)
roll backup --encrypt             # Encrypt with GPG, passphrase prompted

# Named backups
roll backup --name="pre-upgrade" --description="Before major update"

# Quiet operation
roll backup --quiet

# Retention management
roll backup --retention=7         # Auto-cleanup after 7 days
```

Compression runs on the machine that runs `roll`, not in a container, so `xz` and `lz4` must be
installed there (`brew install xz lz4` on macOS); a missing tool is reported before the environment
is stopped. The environment is stopped for a consistent copy and is not started again afterwards.
If any enabled volume fails to back up, the backup stops and no archive is written, rather than
producing an archive that silently lacks that volume.

### Management Commands

```bash
# List available backups
roll backup list

# Show backup information
roll backup info 1672531200

# Clean up old backups
roll backup clean 30              # Remove backups older than 30 days
```

## Restore Commands

### Basic Usage

```bash
# Restore latest backup (all services)
roll restore

# Restore specific backup by timestamp
roll restore 1672531200

# Restore with explicit backup ID
roll restore --backup-id=1672531200
```

### Selective Restoration

```bash
# Restore specific services only
roll restore --services=db,redis

# Restore without configuration files
roll restore --no-config

# Restore specific backup with service selection
roll restore 1672531200 --services=db
```

### Advanced Options

```bash
# Preview what would be restored
roll restore --dry-run

# Force overwrite existing volumes
roll restore --force

# Decrypt encrypted backup (passphrase prompted, or from ROLL_BACKUP_PASSPHRASE)
roll restore --decrypt

# Quiet operation
roll restore --quiet

# Skip integrity verification
roll restore --no-verify

# Skip legacy migration
roll restore --no-legacy-migration
```

`--force` replaces an existing volume only once its archive has been extracted in full: the data
is first unpacked into a temporary volume, and only then is the old volume removed and the new
content copied in. A wrong passphrase, a damaged archive or a full disk therefore leaves the volume
as it was. While it runs, the restore needs room for a second copy of the largest volume. An
encrypted backup's passphrase is checked before the environment is stopped.

## Full Environment Restore

A full backup created with `roll backup --include-source` can be restored
directly using the `restore-full` command. The archive file and destination
directory must both be provided.

```bash
# Restore to a new environment path
roll restore-full backup_envname_1672531200.tar.gz /path/to/newenv

# Quiet forced restore of a specific archive
roll restore-full --quiet --force backup_envname_1672531200.tar.gz /path/to/env

# Restore encrypted backup with prompt
roll restore-full --decrypt backup_envname_1672531200.tar.gz /path/to/newenv
```

## Backup Structure

RollDev creates organized backup archives with the following structure:

```
.roll/backups/
├── 1672531200/                    # Timestamp-based directory
│   ├── volumes/                   # Service volume backups
│   │   ├── db.tar.gz
│   │   ├── redis.tar.gz
│   │   └── elasticsearch.tar.gz
│   ├── config/                    # Configuration files
│   │   ├── .env.roll
│   │   ├── app/etc/env.php
│   │   └── auth.json
│   └── metadata/                  # Backup metadata
│       ├── backup.json            # Rich metadata
│       └── checksums.sha256       # Integrity checksums
├── backup_envname_1672531200.tar.gz  # Final compressed archive
└── latest.tar.gz -> backup_envname_1672531200.tar.gz
```

`.roll/roll-env.yml` is archived as `config/.roll/roll-env.yml`. Backups made before that kept it
at `config/roll-env.yml`; restore still puts that copy back in `.roll/`.

## Configuration Files

The system automatically backs up relevant configuration files:

### Framework-Agnostic Files
- `.env.roll` - RollDev environment configuration
- `.env` - Application environment file
- `composer.json` and `composer.lock` - PHP dependencies
- `auth.json` - Composer authentication

### Magento-Specific Files
- `app/etc/env.php` - Magento configuration
- `.roll/roll-env.yml` - Docker Compose overrides

### Framework-Specific Files
- `config/database.yml` - Rails database configuration
- Other framework-specific configuration files

### Files a Restore Replaces

`roll restore` (and `roll pull`, which runs it) writes the archived copies over the project's own
files without keeping the old ones. Tracked files such as `.env.roll`, `composer.json` and
`composer.lock` come back with `git checkout -- <file>`; for untracked ones such as
`app/etc/env.php` and `auth.json`, copy anything you want to keep before restoring.

Earlier versions saved every overwritten file as `<file>.backup.<epoch>` next to it. Those leftovers
can be deleted; `find . -maxdepth 3 -name '*.backup.[0-9]*' -not -path './vendor/*'` lists them.

## Metadata and Integrity

Each backup includes comprehensive metadata:

```json
{
  "timestamp": 1672531200,
  "date": "2023-01-01T12:00:00+00:00",
  "environment": "myproject",
  "version": "0.2.6.5",
  "services": ["db:mysql:dbdata", "redis:redis:redis"],
  "compression": "gzip",
  "encrypted": false,
  "name": "pre-upgrade",
  "description": "Before major update",
  "include_source": false,
  "exclude_logs": true,
  "docker_compose_version": "2.36.2",
  "platform": "Darwin",
  "architecture": "arm64"
}
```

## Examples

### Daily Development Backup

```bash
# Quick backup of current state
roll backup --quiet --name="daily-$(date +%Y%m%d)"
```

### Pre-Deployment Backup

```bash
# Comprehensive backup before deployment
roll backup all --include-source --name="pre-deploy-v2.1" \
  --description="Full backup before version 2.1 deployment"
```

### Database Migration Backup

```bash
# Database-only backup before migration
roll backup db --name="pre-migration" --compression=xz
```

### Emergency Restore

```bash
# Quick restore of latest backup
roll restore --force

# Restore specific service only
roll restore --services=db --force

# Preview restore without changes
roll restore --dry-run
```

### Encrypted Backup for Production Data

```bash
# Create encrypted backup (prompts for the passphrase)
roll backup --encrypt --compression=xz --name="production-data"

# Restore encrypted backup (prompts for the passphrase)
roll restore --decrypt --backup-id=1672531200
```

## Automation

### Scheduled Backups

Add to your crontab for automated backups:

```bash
# Daily backup at 2 AM with 7-day retention
0 2 * * * cd /path/to/project && roll backup --quiet --retention=7

# Weekly full backup with source code
0 2 * * 0 cd /path/to/project && roll backup --include-source --quiet \
  --name="weekly-$(date +%Y%W)" --retention=30
```

### CI/CD Integration

```bash
# Pre-deployment backup in CI/CD
roll backup --name="pre-deploy-${CI_COMMIT_SHA:0:8}" --quiet

# Post-deployment verification
roll backup info $(roll backup list | tail -1 | awk '{print $9}' | grep -o '[0-9]\{10\}')
```

## Troubleshooting

### Common Issues

**Backup fails with permission errors:**
```bash
# Ensure Docker is running and accessible
docker system info

# Check volume permissions
docker volume inspect ${ROLL_ENV_NAME}_dbdata
```

**Restore fails with existing volumes:**
```bash
# Use force flag to overwrite
roll restore --force

# Or remove volumes manually
docker volume rm ${ROLL_ENV_NAME}_dbdata
```

**`--force` fails with "Could not remove volume … volume is in use":**

Docker will not remove a volume that a container still references, and a stopped container counts.
`roll restore` runs `roll env down --remove-orphans` first whenever the environment has containers,
running or stopped, so this error means something else still holds the volume: a container from
outside this environment, or an `env down` that failed. The restore stops at that volume, before
writing into it, and names the containers holding it. Volumes restored earlier in the same run keep
their new contents, so rerun the whole restore once the containers are gone:

```bash
# Remove the container by the name the error printed (-f also takes a running one), then retry
docker rm -f <name>
roll restore --force
```

**Encrypted backup won't decrypt:**
```bash
# Ensure GPG is installed
which gpg

# Check the passphrase without changing anything: a dry run decrypts one file
roll restore --decrypt --dry-run
```

### Best Practices

1. **Regular Backups**: Create automated daily backups with retention policies
2. **Test Restores**: Periodically test restore procedures in development
3. **Use Descriptive Names**: Name backups with meaningful descriptions
4. **Verify Integrity**: Always verify backup integrity before critical operations
5. **Secure Passwords**: Use strong passphrases for encrypted backups
6. **Monitor Storage**: Keep an eye on backup storage usage
7. **Document Procedures**: Document your backup and restore procedures for your team

### Performance Tips

1. **Exclude Logs**: Log files are left out by default; `--include-logs` keeps them
2. **Choose Compression**: Use `lz4` for speed, `xz` for size, `gzip` for balance
3. **Selective Backups**: Backup only what you need with service selection
4. **Local Storage**: Keep backups on fast local storage for quick access

## Legacy Migration

The restore command automatically handles migration from legacy formats:

- **Warden to Roll**: Automatically converts Warden environments to Roll format
- **Old Backup Format**: Supports backups created with the previous backup system
- **Configuration Migration**: Updates configuration files during restoration

This ensures seamless upgrades and backward compatibility with existing backup archives.

# Encryption Support

RollDev supports GPG encryption for backup files using AES256 cipher with passphrase protection:

```bash
# Create encrypted backup with interactive prompt
roll backup --encrypt

# Unattended: the passphrase from the environment
ROLL_BACKUP_PASSPHRASE=... roll backup --encrypt --quiet

# Restore encrypted backup with interactive prompt
roll restore --decrypt

# Unattended restore
ROLL_BACKUP_PASSPHRASE=... roll restore --force --quiet

# Automatic detection - encrypted backups prompt for password automatically
roll restore 1672531200
```

## Encryption Behavior

- **File Encryption**: Every file of the backup except its metadata is encrypted to `<file>.gpg`
- **Checksum Updates**: Checksums are automatically recalculated for encrypted files
- **Verification**: Integrity verification works seamlessly with encrypted backups
- **Security**: Uses GPG with AES256 cipher and compression
- **Auto-Detection**: Restore automatically detects encrypted backups and prompts for password
- **Passphrase Source**: `--encrypt`/`--decrypt` read `ROLL_BACKUP_PASSPHRASE` from the environment, or prompt when it is not set. The passphrase reaches `gpg` on a file descriptor, never on a command line
- **Not From `.env.roll`**: `ROLL_BACKUP_PASSPHRASE` is only read from the environment `roll` was started with; a value in `.env.roll` is ignored, as that file is usually committed

## Security Best Practices

```bash
# Recommended: prompts, or the environment variable for scripts
roll backup --encrypt                    # Will prompt securely for password
ROLL_BACKUP_PASSPHRASE=... roll backup --encrypt --quiet

# Avoid: the passphrase is visible in shell history and to every process on the machine
roll backup --encrypt=mysecretpassword   # Still works, NOT recommended
```

## Troubleshooting Encryption

If you encounter issues with encrypted backups:

```bash
# Skip verification for problematic encrypted backups
roll backup --encrypt --no-verify

# Check GPG availability
which gpg

# Test decryption in dry-run mode
roll restore --decrypt --dry-run
```

**Note**: Encrypted backups require the same passphrase for restoration. Store your passphrase securely!

## Backup Structure 