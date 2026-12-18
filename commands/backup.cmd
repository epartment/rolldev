#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

BACKUP_DEFAULT_RETENTION_DAYS=30

BACKUP_COMPRESSION="gzip"
BACKUP_EXTENSION=""
BACKUP_ENCRYPT=""
BACKUP_EXCLUDE_LOGS=1
BACKUP_INCLUDE_SOURCE=0
BACKUP_RETENTION_DAYS=$BACKUP_DEFAULT_RETENTION_DAYS
BACKUP_VERIFY=1
BACKUP_QUIET=0
BACKUP_VERBOSE=0
BACKUP_OUTPUT_ID=0
BACKUP_NAME=""
BACKUP_DESCRIPTION=""
BACKUP_DUPLICATE_NAME=""    # New environment name for duplication
BACKUP_DUPLICATE_DOMAIN=""  # New domain for duplication
BACKUP_OUTPUT_DIR=""        # Where the final archive is written (default: BACKUP_BASE_DIR)
BACKUP_ARCHIVE_NAME=""      # Final archive basename, extension appended (default: backup_<env>_<id>)
BACKUP_KEEP_DIR=0           # Keep the uncompressed backup directory alongside the archive
BACKUP_OUTPUT_REDIRECTED=0  # Set when --output-dir is given, whatever path it names
PROGRESS=1

## Volumes are always staged inside the project: that is where the disk space is budgeted, and
## retention cleanup must never be pointed at a shared drop directory holding other projects'
## archives. --output-dir only moves the finished archive.
BACKUP_BASE_DIR="$(resolveBackupBaseDir)"

## Validate --compression and derive the archive suffix. The host compresses, so its tool must exist.
function resolveCompression() {
    case "$BACKUP_COMPRESSION" in
        gzip) BACKUP_EXTENSION=".tar.gz" ;;
        xz) BACKUP_EXTENSION=".tar.xz" ;;
        lz4) BACKUP_EXTENSION=".tar.lz4" ;;
        none) BACKUP_EXTENSION=".tar" ;;
        *) fatal "Invalid compression format: $BACKUP_COMPRESSION. Supported: gzip, xz, lz4, none" ;;
    esac

    local tool=""
    tool="$(compressionToolFor "archive${BACKUP_EXTENSION}")"
    if [[ -n "$tool" ]]; then
        requireHostTool "$tool" "write ${BACKUP_COMPRESSION} backups" || exit 1
    fi
}

## compressStream - compress stdin to stdout in the chosen format
function compressStream() {
    case "$BACKUP_COMPRESSION" in
        gzip) gzip -c ;;
        xz) xz -T0 -c ;;
        lz4) lz4 -q -9 -c ;;
        *) cat ;;
    esac
}

## With --encrypt the passphrase comes from ROLL_BACKUP_PASSPHRASE, else from a prompt;
## --encrypt=<pw> supplies it directly but exposes it in the process list and shell history.
function resolveBackupPassphrase() {
    [[ -n "$BACKUP_ENCRYPT" ]] || return 0

    if [[ "$BACKUP_ENCRYPT" == "PROMPT" ]]; then
        BACKUP_ENCRYPT="$BACKUP_ENV_PASSPHRASE"
    fi
    if [[ -z "$BACKUP_ENCRYPT" ]]; then
        ## quiet mode is an explicit request for no interaction, even on a terminal
        if [[ $BACKUP_QUIET -eq 1 ]]; then
            fatal "Encryption needs a passphrase, but running in quiet mode. Set ROLL_BACKUP_PASSPHRASE in the environment."
        fi
        promptPassword BACKUP_ENCRYPT "ROLL_BACKUP_PASSPHRASE=<password> in the environment" "Enter encryption password" "Confirm encryption password"
    fi

    requireHostTool gpg "encrypt the backup" gnupg || exit 1
}

## The services whose volumes a backup of every enabled service contains
function detectEnabledServices() {
    local services=()

    [[ ${ROLL_DB} -eq 1 ]] && services+=("db")

    if [[ ${ROLL_REDIS} -eq 1 ]]; then
        services+=("redis")
    elif [[ ${ROLL_DRAGONFLY} -eq 1 ]]; then
        services+=("dragonfly")
    elif [[ ${ROLL_VALKEY} -eq 1 ]]; then
        services+=("valkey")
    fi

    if [[ ${ROLL_ELASTICSEARCH} -eq 1 ]]; then
        services+=("elasticsearch")
    elif [[ ${ROLL_OPENSEARCH} -eq 1 ]]; then
        services+=("opensearch")
    fi

    [[ ${ROLL_MONGODB} -eq 1 ]] && services+=("mongodb")
    [[ ${ROLL_RABBITMQ} -eq 1 ]] && services+=("rabbitmq")
    [[ ${ROLL_VARNISH} -eq 1 ]] && services+=("varnish")

    echo "${services[@]}"
}

## serviceDescriptor <service> - "<service>:<type>:<volume>", the form backup.json lists services in
function serviceDescriptor() {
    local type="$1"
    if [[ "$1" == "db" ]]; then
        type="mysql"
        [[ "$DB_DISTRIBUTION" == "postgres" ]] && type="postgres"
    fi
    echo "$1:${type}:$(serviceVolumeSuffix "$1")"
}

## jsonString <value> - a value escaped for a JSON string
function jsonString() {
    local value="${1//\\/\\\\}"
    printf '%s' "${value//\"/\\\"}"
}

function createBackupDirectory() {
    local backup_dir="${BACKUP_BASE_DIR}/$1"
    mkdir -p "$backup_dir"/{volumes,config,metadata}
    echo "$backup_dir"
}

function generateBackupMetadata() {
    local backup_dir="$1"
    local services=("${@:2}")
    local encrypted="false" services_json=""

    [[ -n "$BACKUP_ENCRYPT" ]] && encrypted="true"
    if [[ ${#services[@]} -gt 0 ]]; then
        services_json="$(printf '"%s",' "${services[@]}")"
        services_json="${services_json%,}"
    fi

    cat > "$backup_dir/metadata/backup.json" <<EOF
{
    "timestamp": $(date +%s),
    "date": "$(date -Iseconds)",
    "environment": "${ROLL_ENV_NAME}",
    "version": "$(cat "${ROLL_DIR}/version" 2>/dev/null || echo 'unknown')",
    "services": [${services_json}],
    "compression": "${BACKUP_COMPRESSION}",
    "encrypted": ${encrypted},
    "name": "$(jsonString "$BACKUP_NAME")",
    "description": "$(jsonString "$BACKUP_DESCRIPTION")",
    "include_source": ${BACKUP_INCLUDE_SOURCE},
    "exclude_logs": ${BACKUP_EXCLUDE_LOGS},
    "docker_compose_version": "$(docker compose version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)",
    "platform": "$(uname -s)",
    "architecture": "$(uname -m)"
}
EOF
}

## backupVolume <service> <backup dir> <step> <total> - returns 2 when the volume does not exist
## (skipped), 1 when it could not be read or compressed
##
## The container only streams a plain tar of the volume, read-only; the host compresses it, so the
## helper image needs no compression tool.
function backupVolume() {
    local service_name="$1" backup_dir="$2" step="$3" total="$4"
    local volume_name="" output_file="" err_file="" status=0 excludes=()

    volume_name="${ROLL_ENV_NAME}_$(serviceVolumeSuffix "$service_name")"
    output_file="$backup_dir/volumes/${service_name}${BACKUP_EXTENSION}"

    showProgress "$step" "$total" "Backing up $service_name volume"

    if ! docker volume inspect "$volume_name" >/dev/null 2>&1; then
        logMessage WARNING "Volume $volume_name does not exist, skipping"
        return 2
    fi

    if [[ $BACKUP_EXCLUDE_LOGS -eq 1 ]]; then
        excludes=("--exclude=*.log" "--exclude=*_log" "--exclude=log_*" "--exclude=*.tmp")
    fi

    err_file="$(mktemp "${TMPDIR:-/tmp}/roll-backup.XXXXXX")"
    (
        set -o pipefail
        docker run --rm --mount source="$volume_name",target=/data,readonly "$BACKUP_HELPER_IMAGE" \
            tar -cf - "${excludes[@]}" -C / data \
            | compressStream > "$output_file"
    ) 2>"$err_file" || status=$?

    if [[ $status -ne 0 ]]; then
        logMessage ERROR "Failed to backup $service_name volume (exit $status)"
        logFileLines ERROR "$err_file"
        rm -f "$err_file" "$output_file"
        return 1
    fi

    rm -f "$err_file"
    logMessage SUCCESS "Successfully backed up $service_name volume ($(du -h "$output_file" | cut -f1))"
}

## For a duplication the archived .env.roll already carries the new name and domain
function backupConfigurations() {
    local backup_dir="$1" step="$2" total="$3" config_file="" target_dir=""

    showProgress "$step" "$total" "Backing up configuration files"

    for config_file in .env.roll app/etc/env.php auth.json composer.json composer.lock .env config/database.yml .roll/roll-env.yml; do
        [[ -f "$config_file" ]] || continue

        target_dir="$backup_dir/config"
        if [[ "$config_file" == */* ]]; then
            target_dir="$target_dir/${config_file%/*}"
        fi
        mkdir -p "$target_dir"
        cp "$config_file" "$target_dir/"

        if [[ -n "$BACKUP_DUPLICATE_NAME" && "$config_file" == ".env.roll" ]]; then
            sed_inplace "s/^ROLL_ENV_NAME=.*/ROLL_ENV_NAME=${BACKUP_DUPLICATE_NAME}/" "$target_dir/.env.roll"
            sed_inplace "s/^TRAEFIK_DOMAIN=.*/TRAEFIK_DOMAIN=${BACKUP_DUPLICATE_DOMAIN:-${BACKUP_DUPLICATE_NAME}.test}/" "$target_dir/.env.roll"
            logMessage INFO "Backed up $config_file (modified for duplication: ${BACKUP_DUPLICATE_NAME})"
        else
            logMessage INFO "Backed up $config_file"
        fi
    done

    logMessage SUCCESS "Configuration backup completed"
}

function backupSourceCode() {
    local backup_dir="$1" step="$2" total="$3" output_file=""
    output_file="$backup_dir/source${BACKUP_EXTENSION}"

    showProgress "$step" "$total" "Backing up source code"

    if ! (set -o pipefail; tar "${BACKUP_SOURCE_EXCLUDES[@]}" -cf - . | compressStream > "$output_file"); then
        logMessage ERROR "Failed to backup source code"
        return 1
    fi
    logMessage SUCCESS "Source code backup completed ($(du -h "$output_file" | cut -f1))"
}

## Encrypt every file of the backup except its metadata. The passphrase reaches gpg on fd 0, so it
## never appears in a process's argument list.
function encryptBackup() {
    local backup_dir="$1" file=""

    logMessage INFO "Encrypting backup files..."
    while IFS= read -r -d '' file; do
        if ! printf '%s' "$BACKUP_ENCRYPT" | gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 \
            --cipher-algo AES256 --compress-algo 1 --symmetric --output "${file}.gpg" "$file"
        then
            logMessage ERROR "Failed to encrypt ${file#"$backup_dir"/}"
            return 1
        fi
        rm -f "$file"
        logMessage INFO "Encrypted ${file#"$backup_dir"/}"
    done < <(find "$backup_dir" -type f ! -path "$backup_dir/metadata/*" -print0)

    logMessage SUCCESS "Backup encryption completed"
}

## Checksum every stored file except the metadata, after any encryption, so the list covers exactly
## what restore will read
function writeChecksums() {
    local backup_dir="$1" file=""
    (
        cd "$backup_dir" || exit 1
        : > metadata/checksums.sha256
        while IFS= read -r -d '' file; do
            sha256Digest "${file#./}" >> metadata/checksums.sha256 || exit 1
        done < <(find . -type f ! -path './metadata/*' -print0)
    )
}

function verifyBackup() {
    local backup_dir="$1" verify_output="" failed_files="" line=""

    if [[ $BACKUP_VERIFY -eq 0 || ! -s "$backup_dir/metadata/checksums.sha256" ]]; then
        return 0
    fi

    logMessage INFO "Verifying backup integrity..."
    if verify_output="$(cd "$backup_dir" && sha256Digest -c metadata/checksums.sha256 2>&1)"; then
        logMessage SUCCESS "Backup verification passed"
        return 0
    fi

    logMessage ERROR "Backup verification failed"
    ## `|| true`: grep exits 1 when nothing matches, and an assignment from a command substitution
    ## carries that status - under roll's `set -e` that would lose the list this branch prints
    failed_files="$(printf '%s\n' "$verify_output" | grep -E "(No such file|FAILED)" | head -5)" || true
    while IFS= read -r line; do
        [[ -n "$line" ]] && logMessage ERROR "  $line"
    done <<< "$failed_files"
    return 1
}

## Resolve and validate the archive destination up front. This deliberately runs before
## `env down` and before a single volume is tarred: a drop directory that turns out to be
## missing or read-only after a multi-hour backup means the whole run is thrown away.
function resolveBackupOutputDir() {
    ## --archive-name names a file inside the output directory, so a path separator in it would
    ## silently write somewhere else entirely (`--archive-name=../x`) and skip the checks below.
    if [[ "$BACKUP_ARCHIVE_NAME" == */* ]]; then
        fatal "--archive-name must be a filename, not a path: $BACKUP_ARCHIVE_NAME"
    fi

    if [[ -z "$BACKUP_OUTPUT_DIR" ]]; then
        BACKUP_OUTPUT_DIR="${BACKUP_BASE_DIR}"
        return 0
    fi

    if ! mkdir -p -- "$BACKUP_OUTPUT_DIR" 2>/dev/null; then
        fatal "Cannot create backup output directory: $BACKUP_OUTPUT_DIR"
    fi

    if [[ ! -w "$BACKUP_OUTPUT_DIR" ]]; then
        fatal "Backup output directory is not writable: $BACKUP_OUTPUT_DIR"
    fi

    ## Normalise to an absolute path: the final archive is written from inside a `cd` subshell,
    ## where a relative destination would resolve against the staging directory instead.
    BACKUP_OUTPUT_DIR="$(cd -- "$BACKUP_OUTPUT_DIR" && pwd)"
}

## assertRetentionDays <value> - retention is a whole number of days; 0 disables cleanup
function assertRetentionDays() {
    if [[ ! "$1" =~ ^[0-9]+$ ]]; then
        fatal "Retention must be a whole number of days, got: $1"
    fi
}

function cleanupOldBackups() {
    local old_backup=""

    if [[ $BACKUP_RETENTION_DAYS -le 0 || ! -d "$BACKUP_BASE_DIR" ]]; then
        return 0
    fi

    logMessage INFO "Cleaning up backups older than $BACKUP_RETENTION_DAYS days..."

    while IFS= read -r -d '' old_backup; do
        logMessage INFO "Removing old backup: ${old_backup##*/}"
        rm -rf "$old_backup"
    done < <(find "$BACKUP_BASE_DIR" -maxdepth 1 -type d -name '[0-9]*' -mtime "+$BACKUP_RETENTION_DAYS" -print0)

    find "$BACKUP_BASE_DIR" -maxdepth 1 -name "*.tar*" -mtime "+$BACKUP_RETENTION_DAYS" -delete

    logMessage INFO "Cleanup completed"
}

## abortBackup <backup dir> <message> - remove an incomplete backup and end the command
function abortBackup() {
    rm -rf "$1"
    fatal "$2"
}

## selectServices <backup type> - the enabled services a backup of this type covers
function selectServices() {
    local wanted="" service="" enabled=() selected=()

    case "$1" in
        all) wanted="*" ;;
        db|database) wanted="db" ;;
        redis|dragonfly|valkey) wanted="redis dragonfly valkey" ;;
        elasticsearch|opensearch) wanted="elasticsearch opensearch" ;;
        mongodb) wanted="mongodb" ;;
    esac

    read -r -a enabled <<< "$(detectEnabledServices)"
    for service in "${enabled[@]}"; do
        if [[ "$wanted" == "*" || " $wanted " == *" $service "* ]]; then
            selected+=("$service")
        fi
    done
    echo "${selected[@]}"
}

function performBackup() {
    local backup_type="$1"
    local selected=() successful=() failed=() service="" volume_status=0
    local include_config=0 include_source=0 total_steps=0 current_step=0
    local timestamp="" backup_dir="" archive_name="" archive_path=""

    resolveCompression
    resolveBackupOutputDir
    resolveBackupPassphrase
    if [[ -n "$BACKUP_DUPLICATE_NAME" ]] && ! isValidEnvName "$BACKUP_DUPLICATE_NAME"; then
        fatal "--duplicate-name=\"${BACKUP_DUPLICATE_NAME}\" is invalid: it must match ${ROLL_ENV_NAME_PATTERN} (${ROLL_ENV_NAME_RULE})."
    fi
    if [[ -n "$BACKUP_DUPLICATE_DOMAIN" && ! "$BACKUP_DUPLICATE_DOMAIN" =~ ^[a-z0-9][a-z0-9.-]*$ ]]; then
        fatal "--duplicate-domain=\"${BACKUP_DUPLICATE_DOMAIN}\" is not a valid domain name."
    fi

    read -r -a selected <<< "$(selectServices "$backup_type")"
    case "$backup_type" in
        all)
            include_config=1
            include_source=$BACKUP_INCLUDE_SOURCE
            ;;
        config|configuration)
            include_config=1
            ;;
    esac
    if [[ ${#selected[@]} -eq 0 && $include_config -eq 0 ]]; then
        fatal "No enabled service to back up for '$backup_type'"
    fi

    if [[ ${#selected[@]} -gt 0 ]]; then
        logMessage INFO "Stopping environment for consistent backup..."
        "${ROLL_DIR}/bin/roll" env down >/dev/null 2>&1 \
            || fatal "Could not stop the environment ('roll env down' failed); not backing up volumes that may still be in use."
    fi

    timestamp="$(date +%s)"
    backup_dir="$(createBackupDirectory "$timestamp")"

    logMessage INFO "Starting backup to: $backup_dir"
    logMessage INFO "Backup type: $backup_type, Compression: $BACKUP_COMPRESSION"

    ## services + config + source + metadata
    total_steps=$(( ${#selected[@]} + include_config + include_source + 1 ))

    ## Counters are incremented with an assignment, never `((current_step++))`: roll runs under
    ## `set -e` and a `((expr))` whose value is 0 exits 1, which killed the first increment on
    ## Linux (bash 5) without any message. macOS bash 3.2 does not apply errexit there.
    for service in "${selected[@]}"; do
        current_step=$((current_step + 1))
        volume_status=0
        backupVolume "$service" "$backup_dir" "$current_step" "$total_steps" || volume_status=$?
        case $volume_status in
            0) successful+=("$(serviceDescriptor "$service")") ;;
            2) ;;
            *) failed+=("$service") ;;
        esac
    done
    if [[ ${#failed[@]} -gt 0 ]]; then
        abortBackup "$backup_dir" "Could not back up: ${failed[*]}. The incomplete backup was removed."
    fi

    if [[ $include_config -eq 1 ]]; then
        current_step=$((current_step + 1))
        backupConfigurations "$backup_dir" "$current_step" "$total_steps"
    fi

    if [[ $include_source -eq 1 ]]; then
        current_step=$((current_step + 1))
        backupSourceCode "$backup_dir" "$current_step" "$total_steps" \
            || abortBackup "$backup_dir" "Source code backup failed. The incomplete backup was removed."
    fi

    current_step=$((current_step + 1))
    generateBackupMetadata "$backup_dir" "${successful[@]}"
    showProgress "$current_step" "$total_steps" "Generating metadata"

    if [[ -n "$BACKUP_ENCRYPT" ]]; then
        encryptBackup "$backup_dir" || abortBackup "$backup_dir" "Encryption failed. The incomplete backup was removed."
    fi

    writeChecksums "$backup_dir" || abortBackup "$backup_dir" "Could not write checksums. The incomplete backup was removed."
    verifyBackup "$backup_dir" || abortBackup "$backup_dir" "Backup verification failed. The incomplete backup was removed."

    archive_name="${BACKUP_ARCHIVE_NAME:-backup_${ROLL_ENV_NAME}_${timestamp}}${BACKUP_EXTENSION}"
    archive_path="${BACKUP_OUTPUT_DIR}/${archive_name}"
    logMessage INFO "Creating final backup archive: $archive_name"

    ## The `cd` scopes tar's member paths to "<id>/..." so the archive extracts straight into a
    ## backups directory; the redirect uses the absolute destination so it can land elsewhere.
    ##
    ## pipefail is essential and is NOT set globally in roll: without it the pipeline reports the
    ## compressor's status, and gzip happily exits 0 on a truncated stream from a tar that ran out
    ## of disk. That would report success and then delete the only uncompressed copy below.
    if ! (set -o pipefail; cd "${BACKUP_BASE_DIR}" && tar -cf - "$timestamp" | compressStream > "$archive_path"); then
        rm -f "$archive_path"
        fatal "Failed to create the final backup archive; the uncompressed backup is kept in $backup_dir"
    fi

    ## Only maintain the "latest" pointer when the archive was not redirected. A shared drop
    ## directory holds archives for many environments, where a single `latest` symlink would
    ## be overwritten by whichever project finished last. Keyed on whether --output-dir was
    ## given rather than on comparing the two paths, which differ as strings for the same
    ## directory once symlinks or a relative argument are involved.
    if [[ $BACKUP_OUTPUT_REDIRECTED -eq 0 ]]; then
        (cd "${BACKUP_BASE_DIR}" && ln -sf "$archive_name" "latest${BACKUP_EXTENSION}")
    fi

    if [[ $BACKUP_OUTPUT_ID -eq 1 ]]; then
        ## the backup id alone on stdout, for scripts such as duplicate
        echo "$timestamp"
    else
        logMessage SUCCESS "Backup completed successfully!"
        logMessage INFO "Backup ID: $timestamp"
        logMessage INFO "Archive: $archive_name ($(du -h "$archive_path" | cut -f1))"
        logMessage INFO "Location: ${BACKUP_OUTPUT_DIR}/"
    fi

    ## Clean up the directory version, which the archive already contains. --keep-dir retains it
    ## for a caller that needs a restorable backup left in place - restore reads the directory
    ## form, so archiving the workspace after a backup only yields a restorable copy while the
    ## directory is still there.
    if [[ $BACKUP_KEEP_DIR -eq 0 ]]; then
        rm -rf "$backup_dir"
    else
        logMessage INFO "Keeping uncompressed backup directory: $backup_dir"
    fi

    cleanupOldBackups
    logMessage SUCCESS "Backup process completed!"
}

function listBackups() {
    if [[ ! -d "${BACKUP_BASE_DIR}" ]]; then
        info "No backups found."
        return 0
    fi
    info "Available backups:"
    ls -la "${BACKUP_BASE_DIR}/" | grep -E '^d.*[0-9]{10}$|^-.*backup_.*\.tar' || info "No backups found."
}

function showBackupInfo() {
    local backup_id="$1" metadata_file="" archive_file="" metadata_content=""

    [[ -n "$backup_id" ]] || fatal "Please specify a backup ID"

    metadata_file="${BACKUP_BASE_DIR}/$backup_id/metadata/backup.json"
    if [[ -f "$metadata_file" ]]; then
        metadata_content="$(cat "$metadata_file")"
    else
        archive_file="$(findBackupArchive "$BACKUP_BASE_DIR" "$backup_id")" || fatal "Backup not found for ID: $backup_id"
        requireArchiveTools "$archive_file" || exit 1
        logMessage INFO "Extracting metadata from ${archive_file##*/}..."
        metadata_content="$(decompressFile "$archive_file" | tar -xOf - "$backup_id/metadata/backup.json" 2>/dev/null)" || true
        [[ -n "$metadata_content" ]] || fatal "Could not extract metadata from backup archive"
    fi

    printf '%s\n' "$metadata_content" | jq '.' 2>/dev/null || printf '%s\n' "$metadata_content"
}

BACKUP_COMMAND_PARAMS=()
set -- "${ROLL_PARAMS[@]}" "$@"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h)
            ## Do NOT re-invoke `roll backup --help` here. `backup` is on roll's ROLL_CMD_ANYARGS
            ## list, so roll's own parser stops at --help and passes it straight through to this
            ## script — re-invoking roll lands right back on this branch and recurses forever.
            ## usage.cmd renders ROLL_CMD_HELP (backup.help) and exits on its own.
            source "${ROLL_DIR}/commands/usage.cmd"
            ;;
        --compression=*)
            BACKUP_COMPRESSION="${1#*=}"
            ;;
        --encrypt=*)
            BACKUP_ENCRYPT="${1#*=}"
            ;;
        --encrypt)
            ## the passphrase then comes from ROLL_BACKUP_PASSPHRASE or a prompt
            BACKUP_ENCRYPT="PROMPT"
            ;;
        --no-compression)
            BACKUP_COMPRESSION="none"
            ;;
        --include-logs)
            BACKUP_EXCLUDE_LOGS=0
            ;;
        --include-source)
            BACKUP_INCLUDE_SOURCE=1
            ;;
        --no-parallel)
            ## accepted so existing scripts keep working; volumes are always backed up one at a time
            ;;
        --retention=*)
            BACKUP_RETENTION_DAYS="${1#*=}"
            assertRetentionDays "$BACKUP_RETENTION_DAYS"
            ;;
        --no-verify)
            BACKUP_VERIFY=0
            ;;
        --quiet|-q)
            BACKUP_QUIET=1
            PROGRESS=0
            ;;
        --verbose|-v)
            BACKUP_VERBOSE=1
            ;;
        --output-id)
            BACKUP_OUTPUT_ID=1
            BACKUP_QUIET=1
            PROGRESS=0
            ;;
        --name=*)
            BACKUP_NAME="${1#*=}"
            ;;
        --description=*)
            BACKUP_DESCRIPTION="${1#*=}"
            ;;
        --duplicate-name=*)
            BACKUP_DUPLICATE_NAME="${1#*=}"
            ;;
        --duplicate-domain=*)
            BACKUP_DUPLICATE_DOMAIN="${1#*=}"
            ;;
        --output-dir=*)
            BACKUP_OUTPUT_DIR="${1#*=}"
            BACKUP_OUTPUT_REDIRECTED=1
            ;;
        --archive-name=*)
            BACKUP_ARCHIVE_NAME="${1#*=}"
            ;;
        --keep-dir)
            BACKUP_KEEP_DIR=1
            ;;
        --no-progress)
            PROGRESS=0
            ;;
        --)
            ;;
        -*)
            fatal "Unknown option: $1"
            ;;
        *)
            BACKUP_COMMAND_PARAMS+=("$1")
            ;;
    esac
    shift
done

if [[ ${#BACKUP_COMMAND_PARAMS[@]} -eq 0 ]]; then
    BACKUP_COMMAND_PARAMS=("all")
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

case "${BACKUP_COMMAND_PARAMS[0]}" in
    all|db|database|redis|dragonfly|valkey|elasticsearch|opensearch|mongodb|config|configuration)
        performBackup "${BACKUP_COMMAND_PARAMS[0]}"
        ;;
    list|ls)
        listBackups
        ;;
    info)
        showBackupInfo "${BACKUP_COMMAND_PARAMS[1]:-}"
        ;;
    clean)
        BACKUP_RETENTION_DAYS="${BACKUP_COMMAND_PARAMS[1]:-$BACKUP_DEFAULT_RETENTION_DAYS}"
        assertRetentionDays "$BACKUP_RETENTION_DAYS"
        cleanupOldBackups
        ;;
    *)
        fatal "Unknown command: ${BACKUP_COMMAND_PARAMS[0]}. Available commands: all, db, redis, dragonfly, valkey, elasticsearch, opensearch, mongodb, config, list, info, clean"
        ;;
esac
