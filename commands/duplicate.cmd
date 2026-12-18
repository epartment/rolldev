#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Seconds to wait for the copy's database, and for its php-fpm, after `env up`
DUPLICATE_READY_TIMEOUT=120
DUPLICATE_POLL_SECONDS=2

DUPLICATE_NAME=""
DUPLICATE_INCLUDE_SOURCE=1
DUPLICATE_ENCRYPT=""
DUPLICATE_START_ENV=1
DUPLICATE_UPDATE_URLS=1
DUPLICATE_RUN_MAGENTO_COMMANDS=1
DUPLICATE_DRY_RUN=0
DUPLICATE_QUIET=0
DUPLICATE_FORCE=0
DUPLICATE_VERBOSE=0
PROGRESS=1

set -- "${ROLL_PARAMS[@]}" "$@"
while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h)
            ## Do NOT re-invoke `roll duplicate --help` here. `duplicate` is on roll's ROLL_CMD_ANYARGS
            ## list, so roll's own parser stops at --help and passes it straight through to this
            ## script - re-invoking roll lands right back on this branch and recurses forever.
            ## usage.cmd renders ROLL_CMD_HELP (duplicate.help) and exits on its own.
            source "${ROLL_DIR}/commands/usage.cmd"
            ;;
        --encrypt=*)
            DUPLICATE_ENCRYPT="${1#*=}"
            ;;
        --encrypt)
            ## the passphrase then comes from ROLL_BACKUP_PASSPHRASE or a prompt
            DUPLICATE_ENCRYPT="PROMPT"
            ;;
        --no-source)
            DUPLICATE_INCLUDE_SOURCE=0
            ;;
        --no-start)
            DUPLICATE_START_ENV=0
            ;;
        --no-urls)
            DUPLICATE_UPDATE_URLS=0
            ;;
        --dry-run)
            DUPLICATE_DRY_RUN=1
            ;;
        --quiet|-q)
            DUPLICATE_QUIET=1
            PROGRESS=0
            ;;
        --force|-f)
            DUPLICATE_FORCE=1
            ;;
        --no-magento-commands)
            DUPLICATE_RUN_MAGENTO_COMMANDS=0
            ;;
        --verbose|-v)
            DUPLICATE_VERBOSE=1
            ;;
        --)
            ;;
        -*)
            fatal "Unknown option: $1"
            ;;
        *)
            [[ -z "$DUPLICATE_NAME" ]] && DUPLICATE_NAME="$1"
            ;;
    esac
    shift
done

if [[ -z "$DUPLICATE_NAME" ]]; then
    fatal "Environment name is required. Usage: roll duplicate <new-environment-name> (for example: roll duplicate moduleshop-upgrade)"
fi

## Checked before anything is copied: the name becomes the copy's ROLL_ENV_NAME, which the config
## loader rejects unless it is a valid Docker Compose project name.
if ! isValidEnvName "$DUPLICATE_NAME"; then
    fatal "Environment name \"${DUPLICATE_NAME}\" is invalid: it becomes the Docker Compose project name of the copy, which must match ${ROLL_ENV_NAME_PATTERN} (${ROLL_ENV_NAME_RULE})."
fi

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

DUPLICATE_SOURCE_DIR="$(pwd)"
DUPLICATE_TARGET_DIR="$(dirname "$DUPLICATE_SOURCE_DIR")/${DUPLICATE_NAME}"
DUPLICATE_SOURCE_DOMAIN="${TRAEFIK_DOMAIN:-${ROLL_ENV_NAME}.test}"
DUPLICATE_DOMAIN="${DUPLICATE_NAME}.test"

## executeCommand <description> <command...> - run quietly and show the output only on failure, or
## stream it with --verbose
function executeCommand() {
    local description="$1" output="" status=0
    shift

    if [[ $DUPLICATE_VERBOSE -eq 1 ]]; then
        logMessage INFO "$description"
        "$@" || status=$?
    else
        output="$("$@" 2>&1)" || status=$?
    fi

    if [[ $status -ne 0 ]]; then
        logMessage ERROR "$description failed with exit code: $status"
        if [[ -n "$output" ]]; then
            logMessage ERROR "Output: $output"
        fi
    fi
    return $status
}

## waitFor <description> <seconds> <command...> - rerun the command until it succeeds or time is up
function waitFor() {
    local description="$1" timeout="$2" waited=0
    shift 2

    until "$@" >/dev/null 2>&1; do
        if [[ $waited -ge $timeout ]]; then
            logMessage ERROR "$description was not ready after ${timeout}s"
            return 1
        fi
        sleep "$DUPLICATE_POLL_SECONDS"
        waited=$((waited + DUPLICATE_POLL_SECONDS))
    done
    logVerbose "$description ready after ${waited}s"
}

## With --encrypt the passphrase comes from ROLL_BACKUP_PASSPHRASE, else from a prompt. The nested
## backup and restore get it through ROLL_BACKUP_PASSPHRASE, never on their command line.
function resolveDuplicatePassphrase() {
    if [[ "$DUPLICATE_ENCRYPT" == "PROMPT" ]]; then
        DUPLICATE_ENCRYPT="$BACKUP_ENV_PASSPHRASE"
        if [[ -z "$DUPLICATE_ENCRYPT" ]]; then
            if [[ $DUPLICATE_QUIET -eq 1 ]]; then
                fatal "Encryption needs a passphrase, but running in quiet mode. Set ROLL_BACKUP_PASSPHRASE in the environment."
            fi
            promptPassword DUPLICATE_ENCRYPT "ROLL_BACKUP_PASSPHRASE=<password> in the environment" "Enter encryption password for backup" "Confirm encryption password for backup"
        fi
    fi

    if [[ -n "$DUPLICATE_ENCRYPT" ]]; then
        export ROLL_BACKUP_PASSPHRASE="$DUPLICATE_ENCRYPT"
    else
        unset ROLL_BACKUP_PASSPHRASE
    fi
}

## Print the id of a new data backup of this environment, its .env.roll already renamed for the copy
function createDuplicateBackup() {
    local backup_args=(all "--duplicate-name=${DUPLICATE_NAME}" "--duplicate-domain=${DUPLICATE_DOMAIN}"
        --output-id --name=duplicate-data "--description=Data backup created for duplicating to ${DUPLICATE_NAME}")
    local backup_id="" err_file="" status=0

    if [[ -n "$DUPLICATE_ENCRYPT" ]]; then
        backup_args+=(--encrypt)
    fi

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would create backup with: roll backup ${backup_args[*]}"
        return 0
    fi

    logMessage INFO "Creating backup..."
    err_file="$(mktemp "${TMPDIR:-/tmp}/roll-duplicate.XXXXXX")"
    backup_id="$("${ROLL_DIR}/bin/roll" backup "${backup_args[@]}" 2>"$err_file")" || status=$?

    if [[ $status -ne 0 || ! "$backup_id" =~ $BACKUP_ID_PATTERN ]]; then
        logMessage ERROR "roll backup failed (exit code $status, output '${backup_id}')"
        logFileLines ERROR "$err_file"
        rm -f "$err_file"
        return 1
    fi

    rm -f "$err_file"
    logMessage SUCCESS "Data backup created with ID: $backup_id"
    echo "$backup_id"
}

## copyTree <excludes...> - copy the source project into the target, honouring rsync-style excludes.
## tar is the fallback when rsync is missing; both read the same --exclude patterns the same way.
function copyTree() {
    if command -v rsync >/dev/null 2>&1; then
        if [[ $DUPLICATE_VERBOSE -eq 1 ]]; then
            rsync -av "$@" "$DUPLICATE_SOURCE_DIR/" "$DUPLICATE_TARGET_DIR/" >&2
        else
            rsync -a "$@" "$DUPLICATE_SOURCE_DIR/" "$DUPLICATE_TARGET_DIR/"
        fi
        return
    fi

    (set -o pipefail; (cd "$DUPLICATE_SOURCE_DIR" && tar -cf - "$@" .) | (cd "$DUPLICATE_TARGET_DIR" && tar -xf -))
}

## Create the target directory with the project's files (only .env.roll and .roll/ with
## --no-source; restore then brings back the other configuration files) and rename the copy
function copyProjectFiles() {
    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would create directory: $DUPLICATE_TARGET_DIR"
        logMessage INFO "[DRY RUN] Would copy environment files and source code"
        return 0
    fi

    if [[ -d "$DUPLICATE_TARGET_DIR" ]]; then
        logMessage INFO "Removing existing directory: $DUPLICATE_TARGET_DIR"
        rm -rf -- "$DUPLICATE_TARGET_DIR" || return 1
    fi
    mkdir -p -- "$DUPLICATE_TARGET_DIR" || return 1

    if [[ $DUPLICATE_INCLUDE_SOURCE -eq 1 ]]; then
        logMessage INFO "Copying source code files..."
        copyTree "${BACKUP_SOURCE_EXCLUDES[@]}" "--exclude=vendor/bin" || return 1
    else
        logMessage INFO "Copying the environment configuration only (--no-source)..."
        cp "$DUPLICATE_SOURCE_DIR/.env.roll" "$DUPLICATE_TARGET_DIR/" || return 1
        if [[ -d "$DUPLICATE_SOURCE_DIR/.roll" ]]; then
            (set -o pipefail; (cd "$DUPLICATE_SOURCE_DIR" && tar -cf - --exclude=.roll/backups .roll) | (cd "$DUPLICATE_TARGET_DIR" && tar -xf -)) || return 1
        fi
    fi

    mkdir -p "$DUPLICATE_TARGET_DIR/.roll/backups" || return 1

    if [[ -f "$DUPLICATE_TARGET_DIR/.env.roll" ]]; then
        sed_inplace "s/^ROLL_ENV_NAME=.*/ROLL_ENV_NAME=${DUPLICATE_NAME}/" "$DUPLICATE_TARGET_DIR/.env.roll" || return 1
        sed_inplace "s/^TRAEFIK_DOMAIN=.*/TRAEFIK_DOMAIN=${DUPLICATE_DOMAIN}/" "$DUPLICATE_TARGET_DIR/.env.roll" || return 1
        logMessage INFO "Updated ROLL_ENV_NAME to ${DUPLICATE_NAME} and TRAEFIK_DOMAIN to ${DUPLICATE_DOMAIN}"
    fi

    logMessage SUCCESS "New environment directory created: $DUPLICATE_TARGET_DIR"
}

function copyBackupToTarget() {
    local backup_id="$1" backup_archive=""

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would copy the new backup to $DUPLICATE_TARGET_DIR/.roll/backups"
        return 0
    fi

    backup_archive="$(findBackupArchive "$(resolveBackupBaseDir)" "$backup_id")" || {
        logMessage ERROR "Backup archive not found for ID: $backup_id in $(resolveBackupBaseDir)"
        return 1
    }

    logMessage INFO "Copying backup archive ${backup_archive##*/} to $DUPLICATE_TARGET_DIR/.roll/backups/"
    cp "$backup_archive" "$DUPLICATE_TARGET_DIR/.roll/backups/" || return 1
    logMessage SUCCESS "Backup archive copied"
}

## Run a roll command in the copy, without moving this shell out of the source project
function rollInTarget() {
    (cd "$DUPLICATE_TARGET_DIR" && "${ROLL_DIR}/bin/roll" "$@")
}

function restoreInTarget() {
    local backup_id="$1" restore_args=()

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would restore the new backup in $DUPLICATE_TARGET_DIR"
        return 0
    fi

    restore_args=("--backup-id=${backup_id}" --force)
    if [[ -n "$DUPLICATE_ENCRYPT" ]]; then
        restore_args+=(--decrypt)
    fi

    executeCommand "Restoring backup" rollInTarget restore "${restore_args[@]}" || return 1
    logMessage SUCCESS "Backup restored to new environment"
}

## sqlQuote <value> - a value for a single-quoted SQL string
function sqlQuote() {
    printf '%s' "${1//\'/\'\'}"
}

## replaceDomainIn <table> <column> <where> - replace the source environment's domain with the
## copy's inside each matching value and print the number of rows changed. Replacing the domain
## instead of overwriting the value keeps each scope's own host (nl.<old> becomes nl.<new>).
function replaceDomainIn() {
    local old_domain="" new_domain=""
    old_domain="$(sqlQuote "$DUPLICATE_SOURCE_DOMAIN")"
    new_domain="$(sqlQuote "$DUPLICATE_DOMAIN")"

    rollInTarget db connect -N -s -e \
        "UPDATE $1 SET $2 = REPLACE($2, '${old_domain}', '${new_domain}') WHERE $3; SELECT ROW_COUNT();" </dev/null
}

## rewriteUrls <label> <table> <column> <where>
function rewriteUrls() {
    local label="$1" changed=""

    if ! changed="$(replaceDomainIn "$2" "$3" "$4")"; then
        logMessage ERROR "Updating $label URLs in $2 failed"
        return 1
    fi
    changed="${changed//[[:space:]]/}"
    if [[ "$changed" == "0" ]]; then
        logMessage WARNING "No $label URL in $2 contained ${DUPLICATE_SOURCE_DOMAIN}; URLs left unchanged"
    else
        logMessage INFO "Rewrote ${changed} $label URL value(s) from ${DUPLICATE_SOURCE_DOMAIN} to ${DUPLICATE_DOMAIN}"
    fi
}

## app/etc/env.php can pin base URLs too (a `system` section); same domain replacement
function updateMagentoEnvPhp() {
    local env_php_file="$DUPLICATE_TARGET_DIR/app/etc/env.php"

    if [[ ! -f "$env_php_file" ]]; then
        logMessage WARNING "app/etc/env.php not found, skipping env.php URL update"
        return 0
    fi

    sed_inplace "s|${DUPLICATE_SOURCE_DOMAIN//./\\.}|${DUPLICATE_DOMAIN}|g" "$env_php_file" || return 1
    logMessage INFO "Updated URLs in app/etc/env.php"
}

function runMagentoCommands() {
    local magento_command=""

    if [[ $DUPLICATE_RUN_MAGENTO_COMMANDS -eq 0 ]]; then
        logMessage INFO "Skipping Magento post-duplication commands (--no-magento-commands)"
        return 0
    fi

    if ! waitFor "PHP container" "$DUPLICATE_READY_TIMEOUT" rollInTarget clinotty php -v; then
        logMessage WARNING "Skipping Magento commands; run them in the copy yourself"
        return 0
    fi

    logMessage INFO "Running Magento post-duplication commands..."
    for magento_command in app:config:import setup:upgrade setup:di:compile cache:clean cache:flush; do
        executeCommand "Executing ${magento_command}" rollInTarget magento "$magento_command" \
            || logMessage WARNING "${magento_command} failed; run 'roll magento ${magento_command}' in the copy yourself"
    done
    logMessage SUCCESS "Magento post-duplication commands completed"
}

## Start the copy and point its URLs at the new domain
function updateDatabaseUrls() {
    if [[ $DUPLICATE_UPDATE_URLS -eq 0 ]]; then
        return 0
    fi

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would replace ${DUPLICATE_SOURCE_DOMAIN} with ${DUPLICATE_DOMAIN} in the copy's URLs"
        return 0
    fi

    executeCommand "Starting environment for URL updates" rollInTarget env up -d || return 1
    waitFor "Database" "$DUPLICATE_READY_TIMEOUT" rollInTarget db connect -e 'SELECT 1' </dev/null || return 1

    case "$ROLL_ENV_TYPE" in
        magento2)
            rewriteUrls "Magento 2" core_config_data value "path LIKE 'web/%url%'" || return 1
            updateMagentoEnvPhp || return 1
            runMagentoCommands
            ;;
        magento1)
            rewriteUrls "Magento 1" core_config_data value "path LIKE 'web/%url%'" || return 1
            ;;
        wordpress)
            rewriteUrls "WordPress" wp_options option_value "option_name IN ('home', 'siteurl')" || return 1
            ;;
        *)
            logMessage INFO "No URL update for environment type ${ROLL_ENV_TYPE}"
            ;;
    esac
}

function startNewEnvironment() {
    if [[ $DUPLICATE_START_ENV -eq 0 ]]; then
        return 0
    fi

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would start new environment"
        return 0
    fi

    executeCommand "Starting new environment" rollInTarget env up -d || return 1
    logMessage SUCCESS "New environment started successfully"
}

function performDuplicate() {
    local backup_id=""

    if [[ -d "$DUPLICATE_TARGET_DIR" && $DUPLICATE_FORCE -eq 0 ]]; then
        fatal "Directory $DUPLICATE_TARGET_DIR already exists. Use --force to overwrite."
    fi

    resolveDuplicatePassphrase
    logMessage INFO "Duplicating environment '$ROLL_ENV_NAME' to '$DUPLICATE_NAME'"

    backup_id="$(createDuplicateBackup)" || fatal "Failed to create the data backup; nothing was copied."
    copyProjectFiles || fatal "Failed to set up the new environment directory $DUPLICATE_TARGET_DIR"
    copyBackupToTarget "$backup_id" || fatal "Failed to copy the backup into $DUPLICATE_TARGET_DIR"
    ## restore also signs the certificate for the copy's domain
    restoreInTarget "$backup_id" || fatal "Restoring the backup in $DUPLICATE_TARGET_DIR failed; stopping the duplication"
    updateDatabaseUrls || fatal "Updating the URLs of the copy failed; it is at $DUPLICATE_TARGET_DIR"
    startNewEnvironment || fatal "Failed to start the new environment in $DUPLICATE_TARGET_DIR"

    if [[ $DUPLICATE_DRY_RUN -eq 1 ]]; then
        logMessage SUCCESS "Dry run completed successfully!"
        logMessage INFO "Target directory would be: $DUPLICATE_TARGET_DIR"
        return 0
    fi

    logMessage SUCCESS "Environment duplication completed successfully!"
    logMessage SUCCESS "New environment '$DUPLICATE_NAME' is ready at: $DUPLICATE_TARGET_DIR"
    logMessage INFO "You can access it at: https://app.${DUPLICATE_DOMAIN}"
    logMessage INFO "To switch to the new environment: cd $DUPLICATE_TARGET_DIR"
}

performDuplicate
