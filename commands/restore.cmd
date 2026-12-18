#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## `roll restore [id]` restores a backup into the current project. With --include-source it unpacks
## a full backup archive, source code and all, into a new directory instead, where there is no
## environment to locate yet: the configuration comes out of the backup. restore-full.cmd is this
## file with --include-source prepended to ROLL_PARAMS.
##
## bin/roll puts the arguments before the first flag in ROLL_PARAMS and leaves the rest in "$@", so
## the two are parsed as one list; `roll restore <id>` and `roll restore-full <archive> <dir>` would
## otherwise lose their positional arguments.

RESTORE_INCLUDE_SOURCE=0
RESTORE_BACKUP_ID=""
RESTORE_BACKUP_FILE=""
RESTORE_OUTPUT_DIR=""
RESTORE_SERVICES=()
RESTORE_SELECTED_SERVICES=()
RESTORE_CONFIG=1
RESTORE_VERIFY=1
RESTORE_FORCE=0
RESTORE_DRY_RUN=0
RESTORE_QUIET=0
RESTORE_VERBOSE=0
RESTORE_DECRYPT=""
RESTORE_LEGACY_MIGRATION=1
RESTORE_EXTRACTED_PATH=""
PROGRESS=1

set -- "${ROLL_PARAMS[@]}" "$@"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h)
            ## Do NOT re-invoke `roll restore --help` here. `restore` is on roll's ROLL_CMD_ANYARGS
            ## list, so roll's own parser stops at --help and passes it straight through to this
            ## script - re-invoking roll lands right back on this branch and recurses forever.
            ## usage.cmd renders ROLL_CMD_HELP (restore.help) and exits on its own.
            source "${ROLL_DIR}/commands/usage.cmd"
            ;;
        --include-source)
            RESTORE_INCLUDE_SOURCE=1
            shift
            ;;
        --backup-id=*|--backup=*)
            RESTORE_BACKUP_ID="${1#*=}"
            shift
            ;;
        --services=*)
            IFS=',' read -ra RESTORE_SERVICES <<< "${1#*=}"
            shift
            ;;
        --no-config)
            RESTORE_CONFIG=0
            shift
            ;;
        --no-verify)
            RESTORE_VERIFY=0
            shift
            ;;
        --force|-f)
            RESTORE_FORCE=1
            shift
            ;;
        --dry-run)
            RESTORE_DRY_RUN=1
            shift
            ;;
        --quiet|-q)
            RESTORE_QUIET=1
            PROGRESS=0
            shift
            ;;
        --verbose|-v)
            RESTORE_VERBOSE=1
            shift
            ;;
        --decrypt=*)
            RESTORE_DECRYPT="${1#*=}"
            shift
            ;;
        --decrypt)
            ## the passphrase then comes from ROLL_BACKUP_PASSPHRASE or a prompt
            RESTORE_DECRYPT="PROMPT"
            shift
            ;;
        --no-progress)
            PROGRESS=0
            shift
            ;;
        --no-legacy-migration)
            RESTORE_LEGACY_MIGRATION=0
            shift
            ;;
        --)
            shift
            ;;
        -*)
            fatal "Unknown option: $1"
            ;;
        all)
            ## Legacy alias from the old restore interface ("roll restore all"): all services from
            ## the latest backup, which is already the default - must not be taken as a backup ID
            shift
            ;;
        *)
            if [[ ${RESTORE_INCLUDE_SOURCE} -eq 1 && -z "$RESTORE_BACKUP_FILE" ]]; then
                RESTORE_BACKUP_FILE="$1"
            elif [[ ${RESTORE_INCLUDE_SOURCE} -eq 1 && -z "$RESTORE_OUTPUT_DIR" ]]; then
                RESTORE_OUTPUT_DIR="$1"
            elif [[ -z "$RESTORE_BACKUP_ID" ]]; then
                RESTORE_BACKUP_ID="$1"
            fi
            shift
            ;;
    esac
done

## A full restore creates the target directory and works from inside it, so every later path -
## including resolveBackupBaseDir - answers relative to the restored project rather than to
## wherever the command happened to be run.
if [[ ${RESTORE_INCLUDE_SOURCE} -eq 1 ]]; then
    if [[ -z "$RESTORE_BACKUP_FILE" || -z "$RESTORE_OUTPUT_DIR" ]]; then
        if [[ "${ROLL_CMD_VERB:-restore}" == "restore-full" ]]; then
            fatal "Usage: roll restore-full <archive> <output-dir>"
        fi
        fatal "Usage: roll restore --include-source <archive> <output-dir>"
    fi

    ## resolve the archive before cd, so a relative path still means what the caller typed
    case "$RESTORE_BACKUP_FILE" in
        /*) ;;
        *) RESTORE_BACKUP_FILE="$(pwd)/${RESTORE_BACKUP_FILE}" ;;
    esac

    mkdir -p -- "$RESTORE_OUTPUT_DIR"
    cd -- "$RESTORE_OUTPUT_DIR" || fatal "Could not enter ${RESTORE_OUTPUT_DIR}"
    ROLL_ENV_PATH="$(pwd)"
else
    ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
    loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
fi
assertDockerRunning

## abortRestore <message> - remove the temporary extraction and end the command
function abortRestore() {
    if [[ -n "$RESTORE_EXTRACTED_PATH" ]]; then
        rm -rf "$RESTORE_EXTRACTED_PATH"
    fi
    fatal "$1"
}

## Encrypted backups need a passphrase: --decrypt=<pw>, else ROLL_BACKUP_PASSPHRASE, else a prompt.
## It is tried on the smallest encrypted file, so a wrong one fails here, before the environment is
## stopped or any volume is touched.
function resolveRestorePassphrase() {
    local backup_path="$1"
    detectEncryptedBackup "$backup_path" || return 0

    if [[ -z "$RESTORE_DECRYPT" || "$RESTORE_DECRYPT" == "PROMPT" ]]; then
        RESTORE_DECRYPT="$BACKUP_ENV_PASSPHRASE"
    fi
    if [[ -z "$RESTORE_DECRYPT" ]]; then
        if [[ $RESTORE_QUIET -eq 1 ]]; then
            abortRestore "Encrypted backup, but no passphrase and running in quiet mode. Set ROLL_BACKUP_PASSPHRASE in the environment."
        fi
        promptPassword RESTORE_DECRYPT "ROLL_BACKUP_PASSPHRASE=<password> in the environment" "Encrypted backup detected. Enter decryption password"
    fi

    requireHostTool gpg "decrypt this backup" gnupg || abortRestore "Cannot decrypt the backup."
    if ! verifyDecryptPassphrase "$backup_path"; then
        abortRestore "The passphrase does not decrypt this backup. Nothing was stopped or changed."
    fi
    logMessage INFO "Encrypted backup detected, passphrase verified"
}

## Settle everything that can refuse the restore before the environment is stopped: the database
## toggle, the passphrase, the checksums and which services to restore (RESTORE_SELECTED_SERVICES).
function prepareRestore() {
    local backup_path="$1" service="" available_services=()

    performLegacyMigration

    if [[ ${ROLL_DB:-1} -eq 0 ]]; then
        abortRestore "Database environment is not enabled (ROLL_DB=0)"
    fi

    resolveRestorePassphrase "$backup_path"
    validateBackup "$backup_path" || abortRestore "The backup failed its integrity check; restore it with --no-verify only if you know it is complete."

    read -r -a available_services <<< "$(detectBackupServices "$backup_path")"
    if [[ ${#available_services[@]} -eq 0 ]]; then
        abortRestore "No services found in backup"
    fi
    logMessage INFO "Available services in backup: ${available_services[*]}"

    RESTORE_SELECTED_SERVICES=()
    if [[ ${#RESTORE_SERVICES[@]} -eq 0 ]]; then
        RESTORE_SELECTED_SERVICES=("${available_services[@]}")
    else
        for service in "${RESTORE_SERVICES[@]}"; do
            if containsElement "$service" "${available_services[@]}"; then
                RESTORE_SELECTED_SERVICES+=("$service")
            else
                logMessage WARNING "Service $service not found in backup, skipping"
            fi
        done
    fi

    if [[ ${#RESTORE_SELECTED_SERVICES[@]} -eq 0 ]]; then
        abortRestore "No services to restore"
    fi
    logMessage INFO "Restoring services: ${RESTORE_SELECTED_SERVICES[*]}"
}

## restoreSelectedVolumes <backup path> <first step> <total>
function restoreSelectedVolumes() {
    local backup_path="$1" step="$2" total="$3" service=""
    for service in "${RESTORE_SELECTED_SERVICES[@]}"; do
        logMessage INFO "Restoring ${service} volume..."
        if ! restoreVolume "$service" "$backup_path" "$step" "$total"; then
            abortRestore "Restore stopped at the ${service} volume, which is unchanged. Volumes restored before it hold the backup's data."
        fi
        step=$((step + 1))
    done
}

## restoreConfigOrAbort <backup path> <step> <total> <what has already been restored>
function restoreConfigOrAbort() {
    logMessage INFO "Restoring configuration files..."
    if ! restoreConfigurations "$1" "$2" "$3"; then
        abortRestore "Configuration restore failed; $4"
    fi
}

function finishRestore() {
    if [[ -n "$RESTORE_EXTRACTED_PATH" ]]; then
        rm -rf "$RESTORE_EXTRACTED_PATH"
    fi

    if [[ $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage SUCCESS "Dry run completed successfully!"
        return 0
    fi

    logMessage SUCCESS "Restore completed successfully!"
    signEnvironmentCertificate
    logMessage INFO "You can now start your environment with: roll env up"
}

function performRestore() {
    local backup_id="$1" backup_dir="" backup_path="" archive_file="" total_steps=0

    if [[ -z "$backup_id" ]]; then
        backup_id="$(findLatestBackup)" || fatal "No backups found. Please create a backup first with: roll backup"
        logMessage INFO "No backup ID specified, using latest: $backup_id"
    fi

    backup_dir="$(resolveBackupBaseDir)"
    backup_path="$backup_dir/$backup_id"
    if [[ ! -d "$backup_path" ]]; then
        archive_file="$(findBackupArchive "$backup_dir" "$backup_id")" || fatal "Backup not found: $backup_id"
        backup_path="$(extractBackupArchive "$archive_file" "$backup_dir/${backup_id}_extracted")" \
            || fatal "Could not extract the archive of backup $backup_id"
        RESTORE_EXTRACTED_PATH="$backup_path"
    fi

    prepareRestore "$backup_path"
    logMessage INFO "Restoring backup: $backup_id"
    stopEnvironment

    total_steps=${#RESTORE_SELECTED_SERVICES[@]}
    if [[ $RESTORE_CONFIG -eq 1 ]]; then
        total_steps=$((total_steps + 1))
    fi

    restoreSelectedVolumes "$backup_path" 1 "$total_steps"
    if [[ $RESTORE_CONFIG -eq 1 ]]; then
        restoreConfigOrAbort "$backup_path" "$total_steps" "$total_steps" "the volumes were restored."
    fi

    finishRestore
}

function restoreSourceCode() {
    local backup_path="$1" target_dir="$2" step="$3" total="$4" src_file=""

    showProgress "$step" "$total" "Restoring source code"

    src_file="$(findArchiveFile "$backup_path/source")" || return 0

    if [[ $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would extract source code to $target_dir"
        return 0
    fi

    requireArchiveTools "$src_file" || return 1
    mkdir -p "$target_dir"
    if (set -o pipefail; readArchive "$src_file" | tar -xf - -C "$target_dir"); then
        logMessage SUCCESS "Source code restored"
        return 0
    fi
    logMessage ERROR "Failed to restore source code"
    return 1
}

function performFullRestore() {
    local backup_path="" current_step=0 total_steps=0 source_exists=0

    logMessage INFO "Starting full restore from ${RESTORE_BACKUP_FILE##*/}..."
    logVerbose "Output directory: $ROLL_ENV_PATH"

    if [[ -f "$RESTORE_BACKUP_FILE" ]]; then
        local base_name="${RESTORE_BACKUP_FILE##*/}"
        backup_path="$(extractBackupArchive "$RESTORE_BACKUP_FILE" "$(resolveBackupBaseDir)/${base_name%%.tar*}_extracted")" \
            || fatal "Could not extract $RESTORE_BACKUP_FILE"
        RESTORE_EXTRACTED_PATH="$backup_path"
    elif [[ -d "$RESTORE_BACKUP_FILE" ]]; then
        backup_path="$RESTORE_BACKUP_FILE"
    else
        fatal "Backup file not found: $RESTORE_BACKUP_FILE"
    fi

    ## the environment name comes from the backup until the restored .env.roll is loaded
    ROLL_ENV_NAME="$(backupMetadataValue "$backup_path" environment)"
    if ! isValidEnvName "$ROLL_ENV_NAME"; then
        abortRestore "The backup metadata names no valid environment (\"${ROLL_ENV_NAME}\"); cannot name its volumes."
    fi

    prepareRestore "$backup_path"

    if findArchiveFile "$backup_path/source" >/dev/null; then
        source_exists=1
    fi

    stopEnvironment

    total_steps=$(( ${#RESTORE_SELECTED_SERVICES[@]} + source_exists ))
    if [[ $RESTORE_CONFIG -eq 1 ]]; then
        total_steps=$((total_steps + 1))
    fi

    if [[ $source_exists -eq 1 ]]; then
        current_step=$((current_step + 1))
        logMessage INFO "Restoring source code..."
        restoreSourceCode "$backup_path" "$ROLL_ENV_PATH" "$current_step" "$total_steps" \
            || abortRestore "Source code restore failed; nothing else was restored."
    fi

    if [[ $RESTORE_CONFIG -eq 1 ]]; then
        current_step=$((current_step + 1))
        restoreConfigOrAbort "$backup_path" "$current_step" "$total_steps" "no volume was restored."
        if [[ $RESTORE_DRY_RUN -eq 0 ]]; then
            ## a repeat load of the same project is a no-op, so drop the loaded config first
            resetRollConfig
            loadEnvConfig "$ROLL_ENV_PATH" || abortRestore "The restored .env.roll does not load."
        fi
    fi

    restoreSelectedVolumes "$backup_path" "$((current_step + 1))" "$total_steps"
    finishRestore
}

if [[ ${RESTORE_INCLUDE_SOURCE} -eq 1 ]]; then
    performFullRestore
else
    performRestore "$RESTORE_BACKUP_ID"
fi
