#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Primitives shared by backup, restore, restore-full and duplicate: where backups are staged, how
## an archive is found, read and decompressed, the passphrase, and the restore of one volume.
##
## Compression and encryption always run on the host. The helper container only needs tar, cp and
## stat, so the image it runs in decides nothing about which formats work.

## Helper image that reads and writes volume contents. Pinned so the tar that extracts a backup is
## the same one that wrote it.
BACKUP_HELPER_IMAGE="ubuntu:24.04"

## A backup id is the epoch second the backup started.
BACKUP_ID_PATTERN='^[0-9]{10}$'

## Archive suffixes in the order they are looked for.
BACKUP_ARCHIVE_EXTENSIONS=(".tar.gz" ".tar.xz" ".tar.lz4" ".tar")

## Paths left out of a source-code copy, by `backup --include-source` and by `duplicate`.
BACKUP_SOURCE_EXCLUDES=(
    "--exclude=node_modules"
    "--exclude=var/cache"
    "--exclude=var/log"
    "--exclude=var/session"
    "--exclude=var/tmp"
    "--exclude=storage/logs"
    "--exclude=storage/framework/cache"
    "--exclude=storage/framework/sessions"
    "--exclude=storage/framework/views"
    "--exclude=.roll/backups"
    "--exclude=*.log"
)

## The passphrase for unattended encrypted backups and restores, taken from the process environment
## when roll starts. Captured here, before any configuration is loaded, because the loader exports
## every key of .env.roll and a passphrase must never come from a file that is usually committed.
BACKUP_ENV_PASSPHRASE="${ROLL_BACKUP_PASSPHRASE:-}"

## The directory backups are staged in and looked for.
##
## Deliberately keyed on the working directory rather than ROLL_ENV_PATH: `roll backup` run from a
## project SUB-directory stages into <cwd>/.roll/backups, and restore run from the same place looks
## there too, so the pair agrees. Changing it would relocate where every existing backup is found.
##
## restore-full has no configured environment at all (the config comes out of the backup), so it
## cds into its target directory first and this resolver then answers relative to that.
function resolveBackupBaseDir() {
    echo "$(pwd)/.roll/backups"
}

## Each command in this family carries its own quiet and verbose flags, and only one command's are
## set in a given invocation, so honouring whichever is present serves all four.
function logMessage() {
    if [[ ${BACKUP_QUIET:-0} -eq 1 || ${RESTORE_QUIET:-0} -eq 1 || ${DUPLICATE_QUIET:-0} -eq 1 ]]; then
        return 0
    fi

    local level="$1"
    shift
    case "$level" in
        INFO) info "$@" ;;
        SUCCESS) success "$@" ;;
        WARNING) warning "$@" ;;
        ERROR) error "$@" ;;
        VERBOSE) [[ ${BACKUP_VERBOSE:-0} -eq 1 || ${RESTORE_VERBOSE:-0} -eq 1 || ${DUPLICATE_VERBOSE:-0} -eq 1 ]] && info "[VERBOSE] $*" ;;
    esac

    ## a case branch whose test is false would otherwise become this function's return value and
    ## kill the CLI under set -e
    return 0
}

function logVerbose() {
    logMessage VERBOSE "$@"
    return 0
}

## logFileLines <level> <file> - log every line of a captured stderr file
function logFileLines() {
    local level="$1" file="$2" line=""
    while IFS= read -r line || [[ -n "$line" ]]; do
        logMessage "$level" "  $line"
    done < "$file"
}

function showProgress() {
    [[ $PROGRESS -eq 0 ]] && return
    local current=$1
    local total=$2
    local description="$3"
    local percent=$((current * 100 / total))
    local bar_length=30
    local filled_length=$((percent * bar_length / 100))

    printf "["
    printf "%*s" $filled_length | tr ' ' '='
    printf "%*s" $((bar_length - filled_length)) | tr ' ' '-'
    printf "] %d%% %s\n" $percent "$description"
}

## sha256Digest [args] - sha256sum, or `shasum -a 256` on macOS releases that do not ship sha256sum
function sha256Digest() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}

## requireHostTool <tool> <purpose> [package] - fail naming the missing tool before any work starts
function requireHostTool() {
    if command -v "$1" >/dev/null 2>&1; then
        return 0
    fi
    error "'$1' is needed on this machine to $2, but it is not installed. Install the ${3:-$1} package (Homebrew: brew install ${3:-$1})."
    return 1
}

## compressionToolFor <file> - the host tool for this archive suffix, empty for a plain tar
function compressionToolFor() {
    case "${1%.gpg}" in
        *.tar.gz) echo "gzip" ;;
        *.tar.xz) echo "xz" ;;
        *.tar.lz4) echo "lz4" ;;
    esac
}

## decompressStream <file name> - decompress stdin to stdout according to the name's suffix
function decompressStream() {
    local tool=""
    tool="$(compressionToolFor "$1")"
    if [[ -z "$tool" ]]; then
        cat
    else
        "$tool" -dc
    fi
}

## decompressFile <file> - the decompressed content of an unencrypted archive on stdout
function decompressFile() {
    local tool=""
    tool="$(compressionToolFor "$1")"
    if [[ -z "$tool" ]]; then
        cat "$1"
    else
        "$tool" -dc "$1"
    fi
}

## gpgDecrypt <passphrase> <file> - decrypt to stdout. The passphrase goes in on fd 0, never in argv.
function gpgDecrypt() {
    printf '%s' "$1" | gpg --batch --yes --quiet --pinentry-mode loopback --passphrase-fd 0 --decrypt "$2"
}

## readArchive <file> - the plain tar stream of an archive, decrypting a .gpg with RESTORE_DECRYPT
function readArchive() {
    if [[ "$1" == *.gpg ]]; then
        gpgDecrypt "$RESTORE_DECRYPT" "$1" | decompressStream "$1"
    else
        decompressFile "$1"
    fi
}

## requireArchiveTools <file> - the host tools readArchive needs for this file
function requireArchiveTools() {
    local tool=""
    tool="$(compressionToolFor "$1")"
    if [[ -n "$tool" ]]; then
        requireHostTool "$tool" "read ${1##*/}" || return 1
    fi
    if [[ "$1" == *.gpg ]]; then
        requireHostTool gpg "decrypt ${1##*/}" gnupg || return 1
    fi
    return 0
}

## findArchiveFile <path without suffix> - the first <path><ext>.gpg or <path><ext> that exists
function findArchiveFile() {
    local base="$1" ext=""
    for ext in "${BACKUP_ARCHIVE_EXTENSIONS[@]}"; do
        if [[ -f "${base}${ext}.gpg" ]]; then
            echo "${base}${ext}.gpg"
            return 0
        fi
        if [[ -f "${base}${ext}" ]]; then
            echo "${base}${ext}"
            return 0
        fi
    done
    return 1
}

## findBackupArchive <backups dir> <backup id> - the archive of a backup: the default name first,
## then any archive whose name contains the id (--archive-name, or a copy from another environment)
function findBackupArchive() {
    local backup_dir="$1" backup_id="$2" candidate=""
    if findArchiveFile "${backup_dir}/backup_${ROLL_ENV_NAME}_${backup_id}"; then
        return 0
    fi
    for candidate in "${backup_dir}"/*"${backup_id}"*.tar*; do
        if [[ -f "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

## serviceVolumeSuffix <service> - the named volume a backed-up service keeps its data in
function serviceVolumeSuffix() {
    case "$1" in
        db) echo "dbdata" ;;
        elasticsearch) echo "esdata" ;;
        opensearch) echo "osdata" ;;
        *) echo "$1" ;;
    esac
}

## legacyVolumeFile <backup path> <service> - where the flat layout of older backups kept a volume
## archive; the search engines were stored under short names
function legacyVolumeFile() {
    local short_name="$2"
    case "$2" in
        elasticsearch) short_name="es" ;;
        opensearch) short_name="os" ;;
    esac
    echo "$1/${short_name}.tar.gz"
}

function detectEncryptedBackup() {
    find "$1" -name "*.gpg" -type f | grep -q .
}

## verifyDecryptPassphrase <backup path> - decrypt the smallest encrypted file of the backup with
## RESTORE_DECRYPT, so a wrong passphrase is reported before anything is stopped or replaced
function verifyDecryptPassphrase() {
    local file="" smallest="" size=0 smallest_size=0
    while IFS= read -r -d '' file; do
        size=$(wc -c < "$file")
        if [[ -z "$smallest" || $size -lt $smallest_size ]]; then
            smallest="$file"
            smallest_size=$size
        fi
    done < <(find "$1" -name "*.gpg" -type f -print0)

    [[ -z "$smallest" ]] && return 0
    gpgDecrypt "$RESTORE_DECRYPT" "$smallest" >/dev/null 2>&1
}

## findLatestBackup - the newest backup id: a backup directory (kept with --keep-dir) wins over an
## archive, as `roll pull` restores from the directory it unpacked
function findLatestBackup() {
    local backup_dir="" entry="" name="" latest=""
    backup_dir="$(resolveBackupBaseDir)"
    [[ -d "$backup_dir" ]] || return 1

    for entry in "$backup_dir"/*; do
        name="${entry##*/}"
        if [[ -d "$entry" && "$name" =~ $BACKUP_ID_PATTERN ]]; then
            latest="$name"
        fi
    done

    if [[ -z "$latest" ]]; then
        for entry in "$backup_dir"/backup_*_*.tar*; do
            name="${entry##*_}"
            name="${name%%.*}"
            if [[ -f "$entry" && "$name" =~ $BACKUP_ID_PATTERN ]]; then
                latest="$name"
            fi
        done
    fi

    [[ -n "$latest" ]] || return 1
    echo "$latest"
}

## extractBackupArchive <archive> <directory> - unpack a backup archive and print the directory. An
## existing directory is reused, so a second restore of the same archive skips the extraction.
function extractBackupArchive() {
    local archive_file="$1" extract_dir="$2"

    if [[ -d "$extract_dir" ]]; then
        logVerbose "Found already extracted backup at: $extract_dir"
        echo "$extract_dir"
        return 0
    fi

    requireArchiveTools "$archive_file" || return 1
    logMessage INFO "Extracting backup archive: ${archive_file##*/}"
    logVerbose "Extract destination: $extract_dir"
    mkdir -p "$extract_dir"

    if (set -o pipefail; decompressFile "$archive_file" | tar -xf - -C "$extract_dir" --strip-components=1); then
        echo "$extract_dir"
        return 0
    fi

    logMessage ERROR "Failed to extract backup archive ${archive_file##*/}"
    rm -rf "$extract_dir"
    return 1
}

function validateBackup() {
    local backup_path="$1"

    if [[ $RESTORE_VERIFY -eq 0 ]]; then
        return 0
    fi

    logMessage INFO "Validating backup integrity..."

    if [[ ! -f "$backup_path/metadata/backup.json" ]]; then
        logMessage WARNING "Backup metadata not found, proceeding with legacy format"
        return 0
    fi

    if [[ -s "$backup_path/metadata/checksums.sha256" ]]; then
        if (cd "$backup_path" && sha256Digest -c metadata/checksums.sha256 >/dev/null 2>&1); then
            logMessage SUCCESS "Backup integrity verified"
            return 0
        fi
        logMessage ERROR "Backup integrity check failed"
        return 1
    fi

    logMessage SUCCESS "Backup validation completed"
    return 0
}

## backupMetadataValue <backup path> <key> - a string value from the backup's metadata JSON
function backupMetadataValue() {
    local metadata_file="$1/metadata/backup.json"
    [[ -f "$metadata_file" ]] || return 0
    sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"]*\\)\".*/\\1/p" "$metadata_file" | head -1
}

function detectBackupServices() {
    local backup_path="$1" volume_file="" service="" services=()

    if [[ -d "$backup_path/volumes" ]]; then
        for volume_file in "$backup_path/volumes"/*; do
            if [[ -f "$volume_file" ]]; then
                volume_file="${volume_file##*/}"
                services+=("${volume_file%%.tar*}")
            fi
        done
    else
        for service in db redis elasticsearch opensearch; do
            if [[ -f "$(legacyVolumeFile "$backup_path" "$service")" ]]; then
                services+=("$service")
            fi
        done
    fi

    echo "${services[@]}"
}

## warnUnmountedSearchVolume <service> - a search-index volume is only mounted when its engine is
## enabled. Skipped without a .env.roll: a full restore takes its configuration out of the backup,
## so at this point every toggle reads as unset.
function warnUnmountedSearchVolume() {
    [[ -f "${ROLL_ENV_PATH}/.env.roll" ]] || return 0
    if [[ "$1" == "elasticsearch" && "${ROLL_ELASTICSEARCH}" != "1" ]]; then
        logMessage WARNING "Backup contains an Elasticsearch index but ROLL_ELASTICSEARCH is not enabled - the restored volume will not be mounted by 'roll env up'"
    elif [[ "$1" == "opensearch" && "${ROLL_OPENSEARCH}" != "1" ]]; then
        logMessage WARNING "Backup contains an OpenSearch index but ROLL_OPENSEARCH is not enabled - the restored volume will not be mounted by 'roll env up'"
    fi
    return 0
}

## createEnvVolume <volume> - create a volume carrying the labels docker compose expects of it
function createEnvVolume() {
    local compose_version=""
    compose_version="$(docker compose version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1)" || true
    docker volume create "$1" \
        --label com.docker.compose.project="$ROLL_ENV_NAME" \
        --label com.docker.compose.version="$compose_version" \
        --label com.docker.compose.volume="${1#"${ROLL_ENV_NAME}"_}" >/dev/null
}

## removeEnvVolume <volume> - Docker refuses to remove a volume any container references, stopped
## ones included. A volume that could not be removed must never be restored into, so report who
## holds it and fail.
function removeEnvVolume() {
    local volume_name="$1" rm_output="" holders=""
    logMessage INFO "Removing existing volume: $volume_name"
    if rm_output="$(docker volume rm "$volume_name" 2>&1)"; then
        return 0
    fi

    holders="$(docker ps -a --filter volume="$volume_name" --format '{{.Names}}' 2>/dev/null | tr '\n' ' ')" || true
    holders="${holders% }"
    logMessage ERROR "Could not remove volume $volume_name: $rm_output"
    if [[ -n "$holders" ]]; then
        logMessage ERROR "Containers still holding it (running or stopped): $holders"
    fi
    logMessage ERROR "Remove them first - 'roll env down' for this environment's containers, 'docker rm -f <name>' for any other (running or stopped) - then rerun the restore."
    return 1
}

## extractIntoVolume <archive> <volume> - unpack a volume archive into a volume, printing the errors
## of gpg, the decompressor and tar when it fails.
##
## The archive's top-level entry is stripped, and with it the ownership of the data directory, while
## a fresh volume root is root:root. Containers that start as root chown it themselves, but
## Elasticsearch and OpenSearch run as uid 1000 and die at boot with
## `AccessDeniedException: .../data/.es_temp_file`. So the root takes the owner of the restored
## content - what the service's own volume held, which survives an image changing uid.
function extractIntoVolume() {
    local backup_file="$1" volume_name="$2" err_file="" status=0
    local fix_volume_root='root_ref=$(find /data -mindepth 1 -maxdepth 1 -print -quit); [ -z "$root_ref" ] || chown "$(stat -c %u:%g "$root_ref")" /data'

    err_file="$(mktemp "${TMPDIR:-/tmp}/roll-restore.XXXXXX")"
    (
        set -o pipefail
        readArchive "$backup_file" \
            | docker run --rm -i --mount source="$volume_name",target=/data "$BACKUP_HELPER_IMAGE" \
                sh -c "cd /data && tar -xf - --strip-components=1 && { $fix_volume_root; }"
    ) 2>"$err_file" || status=$?

    if [[ $status -ne 0 ]]; then
        logFileLines ERROR "$err_file"
    fi
    rm -f "$err_file"
    return $status
}

## restoreVolume <service> <backup path> <step> <total>
##
## An existing volume is only replaced once the archive has been extracted in full: it goes into a
## staging volume first, and only then is the old volume removed and the staged content copied in.
## A wrong passphrase, a truncated archive or a full disk therefore leaves the old volume as it was.
## A volume that does not exist yet has nothing to protect and is extracted into directly.
function restoreVolume() {
    local service_name="$1" backup_path="$2" step="$3" total="$4"
    local volume_name="" backup_file="" staging_volume=""

    showProgress "$step" "$total" "Restoring $service_name volume"
    volume_name="${ROLL_ENV_NAME}_$(serviceVolumeSuffix "$service_name")"

    backup_file="$(findArchiveFile "$backup_path/volumes/${service_name}")" || backup_file=""
    if [[ -z "$backup_file" && -f "$(legacyVolumeFile "$backup_path" "$service_name")" ]]; then
        backup_file="$(legacyVolumeFile "$backup_path" "$service_name")"
    fi
    if [[ -z "$backup_file" ]]; then
        logMessage WARNING "Backup file not found for service: $service_name"
        return 0
    fi
    logVerbose "Restoring $service_name from $backup_file into volume $volume_name"

    warnUnmountedSearchVolume "$service_name"

    if [[ $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would restore $service_name from ${backup_file##*/} to volume $volume_name"
        return 0
    fi

    if [[ "$backup_file" == *.gpg && -z "$RESTORE_DECRYPT" ]]; then
        logMessage ERROR "Encrypted backup file found but no decryption password provided"
        return 1
    fi
    requireArchiveTools "$backup_file" || return 1

    if ! docker volume inspect "$volume_name" >/dev/null 2>&1; then
        createEnvVolume "$volume_name" || return 1
        if ! extractIntoVolume "$backup_file" "$volume_name"; then
            docker volume rm "$volume_name" >/dev/null 2>&1 || true
            logMessage ERROR "Failed to restore $service_name volume"
            return 1
        fi
        logMessage SUCCESS "Successfully restored $service_name volume"
        return 0
    fi

    if [[ $RESTORE_FORCE -ne 1 ]]; then
        logMessage ERROR "Volume $volume_name already exists. Use --force to overwrite."
        return 1
    fi

    staging_volume="${volume_name}_restore_$$"
    docker volume create "$staging_volume" >/dev/null || return 1
    if ! extractIntoVolume "$backup_file" "$staging_volume"; then
        docker volume rm "$staging_volume" >/dev/null 2>&1 || true
        logMessage ERROR "Failed to restore $service_name volume; $volume_name was left unchanged"
        return 1
    fi

    if ! removeEnvVolume "$volume_name"; then
        docker volume rm "$staging_volume" >/dev/null 2>&1 || true
        return 1
    fi

    if ! createEnvVolume "$volume_name"; then
        logMessage ERROR "Could not re-create $volume_name; the restored $service_name data is kept in volume $staging_volume"
        return 1
    fi
    if ! docker run --rm --mount source="$staging_volume",target=/from --mount source="$volume_name",target=/to \
        "$BACKUP_HELPER_IMAGE" cp -a /from/. /to/
    then
        logMessage ERROR "Could not copy the restored $service_name data into $volume_name; it is kept in volume $staging_volume"
        return 1
    fi
    docker volume rm "$staging_volume" >/dev/null 2>&1 || true

    logMessage SUCCESS "Successfully restored $service_name volume"
}

## Convert a Warden project in the working directory to roll before restoring into it: .env becomes
## .env.roll with WARDEN renamed to ROLL, .warden/ becomes .roll/, and the legacy negative key
## ROLL_NO_STATIC_CACHING is translated. Runs only when there is a .env and no .env.roll yet.
function performLegacyMigration() {
    local current_dir=""
    current_dir="$(pwd)"

    if [[ $RESTORE_LEGACY_MIGRATION -eq 0 || -f "$current_dir/.env.roll" || ! -f "$current_dir/.env" ]]; then
        return 0
    fi

    if [[ $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would migrate the Warden configuration in $current_dir to roll"
        return 0
    fi

    logMessage INFO "Performing legacy Warden to Roll migration..."
    cp "$current_dir/.env" "$current_dir/.env.backup.$(date +%s)"
    sed_inplace 's/WARDEN/ROLL/g' "$current_dir/.env"

    if [[ -d "$current_dir/.warden" ]]; then
        mv "$current_dir/.warden" "$current_dir/.roll"
        if [[ -f "$current_dir/.roll/warden-env.yml" ]]; then
            mv "$current_dir/.roll/warden-env.yml" "$current_dir/.roll/roll-env.yml"
            sed_inplace 's/WARDEN/ROLL/g;s/warden/roll/g' "$current_dir/.roll/roll-env.yml"
        fi
    fi

    translateNoStaticCaching "$current_dir/.env"

    if grep -q 'ROLL_' "$current_dir/.env"; then
        mv "$current_dir/.env" "$current_dir/.env.roll"
    fi

    logMessage SUCCESS "Legacy migration completed"
}

## translateNoStaticCaching <env file> - ROLL_NO_STATIC_CACHING is in no schema, while
## ROLL_MAGENTO_STATIC_CACHING=1 selects the production nginx template, so the value is inverted.
## Absent means schema default 0, so nothing is written.
function translateNoStaticCaching() {
    local env_file="$1" legacy_value="" static_caching=1
    grep -q '^[[:space:]]*ROLL_NO_STATIC_CACHING=' "$env_file" || return 0

    legacy_value="$(sed -n 's/^[[:space:]]*ROLL_NO_STATIC_CACHING=//p' "$env_file" | tail -n 1)"
    legacy_value="${legacy_value//[[:space:]]/}"
    if [[ "$legacy_value" == "1" ]]; then
        static_caching=0
    fi
    sed_inplace '/^[[:space:]]*ROLL_NO_STATIC_CACHING=/d' "$env_file"
    echo "ROLL_MAGENTO_STATIC_CACHING=${static_caching}" >> "$env_file"
}

## decryptConfigInto <encrypted source> <target path>
## Decrypt into a private temporary file next to the target and write the target only once gpg has
## succeeded. Redirecting gpg straight into the target truncated it before decryption started, so a
## wrong passphrase or a damaged archive left an empty env.php or auth.json, and the restore keeps no
## copy of the original. `cat >` rather than `mv` keeps the target's own owner and mode.
function decryptConfigInto() {
    local source_file="$1" target_path="$2" tmp_file=""

    tmp_file="$(mktemp "${target_path}.restore.XXXXXX")" || return 1

    if gpgDecrypt "$RESTORE_DECRYPT" "$source_file" > "$tmp_file" \
        && cat "$tmp_file" > "$target_path"
    then
        rm -f "$tmp_file"
        return 0
    fi

    rm -f "$tmp_file"
    return 1
}

## restoreConfigFile <source> <target> <label> - put one archived config file back in the project.
##
## The existing file is overwritten without keeping a copy. Restores used to save it as
## `<file>.backup.<epoch>` beside the original, so every `roll pull` whose archived .env.roll,
## env.php, auth.json or composer.lock differed left more of them in the project (credentials
## included). The tracked files come back with `git checkout`, and for env.php and auth.json the
## archived copy is the one wanted.
function restoreConfigFile() {
    local source_file="$1" target_path="$2" label="$3"

    if [[ $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would restore $label to $target_path"
        return 0
    fi

    if [[ "$source_file" != *.gpg ]]; then
        if mkdir -p "$(dirname "$target_path")" && cp "$source_file" "$target_path"; then
            logMessage INFO "Restored $label"
            return 0
        fi
        logMessage ERROR "Could not write $target_path"
        return 1
    fi

    mkdir -p "$(dirname "$target_path")" || return 1

    if [[ -z "$RESTORE_DECRYPT" ]]; then
        logMessage ERROR "Encrypted config file found but no decryption password provided"
        return 1
    fi
    if decryptConfigInto "$source_file" "$target_path"; then
        logMessage INFO "Decrypted and restored $label"
        return 0
    fi
    logMessage ERROR "Failed to decrypt $label"
    return 1
}

## restoreConfigurations <backup path> <step> <total> - fails, without exiting, on the first file
## that cannot be restored
function restoreConfigurations() {
    local backup_path="$1" step="$2" total="$3"
    local config_source_dir="$backup_path/config" current_dir="" file="" config_file="" relative_path=""

    if [[ $RESTORE_CONFIG -eq 0 ]]; then
        return 0
    fi

    showProgress "$step" "$total" "Restoring configuration files"
    current_dir="$(pwd)"

    if [[ -d "$config_source_dir" ]]; then
        while IFS= read -r -d '' config_file; do
            relative_path="${config_file#"$config_source_dir"/}"
            relative_path="${relative_path%.gpg}"
            ## backups before roll-env.yml was archived under .roll/ kept it at the config root
            if [[ "$relative_path" == "roll-env.yml" ]]; then
                relative_path=".roll/roll-env.yml"
            fi
            restoreConfigFile "$config_file" "$current_dir/$relative_path" "$relative_path" || return 1
        done < <(find "$config_source_dir" -type f -print0)
    else
        ## the flat layout of older backups kept only these two, in the backup root
        for file in env.php auth.json; do
            config_file="$(findPlainOrEncrypted "$backup_path/$file")" || continue
            relative_path="$file"
            if [[ "$file" == "env.php" ]]; then
                relative_path="app/etc/env.php"
            fi
            restoreConfigFile "$config_file" "$current_dir/$relative_path" "$file" || return 1
        done
    fi

    logMessage SUCCESS "Configuration restore completed"
}

## findPlainOrEncrypted <path> - <path>.gpg or <path>, whichever exists
function findPlainOrEncrypted() {
    if [[ -f "$1.gpg" ]]; then
        echo "$1.gpg"
    elif [[ -f "$1" ]]; then
        echo "$1"
    else
        return 1
    fi
}

## Sign the environment's certificate when it has none, or one that expires within 30 days or that
## the current root CA did not sign. `sign-certificate <domain>` already covers <domain> and
## *.<domain>, and reloads traefik itself when it runs.
function signEnvironmentCertificate() {
    local domain="${TRAEFIK_DOMAIN:-${ROLL_ENV_NAME}.test}"
    local ca_file="${ROLL_SSL_DIR}/rootca/certs/ca.cert.pem"
    local cert_file="${ROLL_SSL_DIR}/certs/${domain}.crt.pem"
    local renew_window_seconds=2592000
    local sign_status=0

    if [[ ! -f "$ca_file" ]]; then
        logMessage WARNING "Root CA not found. Run 'roll install' first to enable SSL certificates."
        return 0
    fi

    if [[ -f "$cert_file" ]] \
        && openssl x509 -checkend "$renew_window_seconds" -noout -in "$cert_file" >/dev/null 2>&1 \
        && openssl verify -CAfile "$ca_file" "$cert_file" >/dev/null 2>&1
    then
        logVerbose "Certificate for ${domain} is valid for at least 30 more days, not signing a new one"
        return 0
    fi

    logMessage INFO "Signing SSL certificate for ${domain}..."
    if [[ ${RESTORE_VERBOSE:-0} -eq 1 ]]; then
        "${ROLL_DIR}/bin/roll" sign-certificate "$domain" || sign_status=$?
    else
        "${ROLL_DIR}/bin/roll" sign-certificate "$domain" >/dev/null 2>&1 || sign_status=$?
    fi

    if [[ $sign_status -eq 0 ]]; then
        logMessage SUCCESS "SSL certificate signed for ${domain}"
    else
        logMessage WARNING "Failed to sign certificate for ${domain}"
    fi
}


## Bring the environment down before restoring into it.
##
## A full restore has no .env.roll yet, because the configuration is inside the backup, and the env
## commands require one, hence the guard.
##
## Stopped containers count: Docker will not remove a volume that any container references, running
## or not, so a stopped environment left in place made every `restore --force` fail on its first
## volume. `--remove-orphans` takes the containers of services the current .env.roll no longer
## enables as well (an Elasticsearch left behind after a switch to OpenSearch still holds esdata).
## Volumes are kept - restoreVolume decides per volume what to replace.
##
## A dry run only reports the teardown: `env down` removes containers, which --dry-run promises
## not to touch.
function stopEnvironment() {
    logVerbose "Environment path: ${ROLL_ENV_PATH}"

    if [[ ! -f "${ROLL_ENV_PATH}/.env.roll" ]]; then
        logMessage INFO "No environment configuration found yet, skipping stop"
        return 0
    fi

    logVerbose "Checking for containers with project: ${ROLL_ENV_NAME}"
    local env_containers
    env_containers="$(docker ps -a --filter "label=com.docker.compose.project=${ROLL_ENV_NAME}" -q)" || true

    if [[ -n "${env_containers}" && $RESTORE_DRY_RUN -eq 1 ]]; then
        logMessage INFO "[DRY RUN] Would stop the environment and remove its containers (roll env down --remove-orphans)"
    elif [[ -n "${env_containers}" ]]; then
        logMessage INFO "Stopping environment..."
        if [[ ${RESTORE_QUIET:-0} -eq 1 ]]; then
            "${ROLL_DIR}/bin/roll" env down --remove-orphans >/dev/null 2>&1 || true
        else
            "${ROLL_DIR}/bin/roll" env down --remove-orphans || true
        fi
    else
        logVerbose "No containers for this environment"
    fi

    return 0
}
