#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Configuration Management System
## Compatible with Bash 3.2+ (macOS default)
## Cross-platform: Linux, macOS, WSL

# Configuration cache using simple arrays instead of associative arrays for Bash 3.2 compatibility
ROLL_CONFIG_CACHE_KEYS=()
ROLL_CONFIG_CACHE_VALUES=()
ROLL_CONFIG_LOADED_FILES=()

## Where roll's images are published, unless ROLL_IMAGE_REPOSITORY says otherwise. Code that runs
## without a configuration load falls back to this name rather than repeating the literal.
ROLL_IMAGE_REPOSITORY_DEFAULT="ghcr.io/epartment/roll"

# Configuration schema using indexed arrays
ROLL_CONFIG_SCHEMA_KEYS=()
ROLL_CONFIG_SCHEMA_VALUES=()

# Which config file each key came from. Global config (~/.roll/.env{,.roll}) is loaded into the same
# cache as the project's .env.roll, so the resolved value alone cannot answer "did THIS project pin
# this?" - the version-pin checks below need the origin, not the value.
ROLL_GLOBAL_CONFIG_KEYS=()
ROLL_GLOBAL_CONFIG_VALUES=()
ROLL_PROJECT_CONFIG_KEYS=()

# The project directory whose configuration is loaded, empty until a load has succeeded, and the
# variables postProcessConfig exported itself. resetRollConfig uses both to undo a load.
ROLL_CONFIG_LOADED_PATH=""
ROLL_CONFIG_DERIVED_KEYS=()

## findConfigIndex <key>
## Sets ROLL_CONFIG_INDEX to the key's position in the config cache, or -1. Returns its answer in a
## variable rather than on stdout, because it runs several times for every key on every load and a
## $(...) caller would fork for each call.
function findConfigIndex() {
    local key="$1" i=0
    ROLL_CONFIG_INDEX=-1
    while [[ $i -lt ${#ROLL_CONFIG_CACHE_KEYS[@]} ]]; do
        if [[ "${ROLL_CONFIG_CACHE_KEYS[$i]}" == "$key" ]]; then
            ROLL_CONFIG_INDEX=$i
            return 0
        fi
        i=$((i + 1))
    done
}

## getSchema <key>
## Sets ROLL_SCHEMA to the key's `type:constraint` schema entry, or to empty for an unknown key.
## Same reason as findConfigIndex for returning it in a variable.
function getSchema() {
    local key="$1" i=0
    ROLL_SCHEMA=""
    while [[ $i -lt ${#ROLL_CONFIG_SCHEMA_KEYS[@]} ]]; do
        if [[ "${ROLL_CONFIG_SCHEMA_KEYS[$i]}" == "$key" ]]; then
            ROLL_SCHEMA="${ROLL_CONFIG_SCHEMA_VALUES[$i]}"
            return 0
        fi
        i=$((i + 1))
    done
}

## Helper function to check if file is loaded
function isFileLoaded() {
    local file="$1"
    local loaded_file
    for loaded_file in "${ROLL_CONFIG_LOADED_FILES[@]}"; do
        if [[ "$loaded_file" == "$file" ]]; then
            return 0
        fi
    done
    return 1
}

# Initialize configuration schema
function initConfigSchema() {
    # Skip if already initialized
    if [[ ${#ROLL_CONFIG_SCHEMA_KEYS[@]} -gt 0 ]]; then
        return 0
    fi
    
    # Core Roll configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_NAME); ROLL_CONFIG_SCHEMA_VALUES+=("string:required")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_TYPE); ROLL_CONFIG_SCHEMA_VALUES+=("string:required")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_SUBT); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Service toggles (boolean with defaults)
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_NGINX); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_DB); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_REDIS); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_DRAGONFLY); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_VALKEY); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_VARNISH); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ELASTICSEARCH); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_OPENSEARCH); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ELASTICVUE); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_REDISINSIGHT); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_RABBITMQ); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_MONGODB); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_BROWSERSYNC); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_PUBLISH_PORTS); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ## Registered so that setting it is not itself reported as an unknown key, but declared
    ## optional rather than defaulted: setConfigDefault() exports a schema default unconditionally
    ## once a key has one, which would overwrite the value an unattended caller passed in the
    ## environment. advisory() in utils/core.sh reads it from there.
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ADVISORIES); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:optional")
    ## Optional for the same reason: autoCleanupRollImages() in utils/images.sh falls back to 1
    ## itself, so an exported schema default cannot override ROLL_IMAGE_AUTO_CLEANUP=0 from a caller.
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_IMAGE_AUTO_CLEANUP); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SELENIUM); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SELENIUM_DEBUG); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_TEST_DB); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ALLURE); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_MAGEPACK); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_INCLUDE_GIT); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    
    # Traefik configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(TRAEFIK_DOMAIN); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(TRAEFIK_SUBDOMAIN); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(TRAEFIK_LISTEN); ROLL_CONFIG_SCHEMA_VALUES+=("string:127.0.0.1")
    
    # PHP configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(PHP_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(PHP_XDEBUG_3); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(PHP_MEMORY_LIMIT); ROLL_CONFIG_SCHEMA_VALUES+=("string:2G")
    
    # Composer configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(COMPOSER_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Database configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(DB_DISTRIBUTION); ROLL_CONFIG_SCHEMA_VALUES+=("string:mariadb")
    ROLL_CONFIG_SCHEMA_KEYS+=(DB_DISTRIBUTION_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(MYSQL_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(MARIADB_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Service version configurations
    ROLL_CONFIG_SCHEMA_KEYS+=(ELASTICSEARCH_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ELASTICSEARCH_JAVA_OPTS); ROLL_CONFIG_SCHEMA_VALUES+=("string:-Xms64m -Xmx512m")
    ROLL_CONFIG_SCHEMA_KEYS+=(RABBITMQ_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(REDIS_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(DRAGONFLY_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(VALKEY_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(VARNISH_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(OPENSEARCH_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(OPENSEARCH_JAVA_OPTS); ROLL_CONFIG_SCHEMA_VALUES+=("string:-Xms64m -Xmx512m")
    ROLL_CONFIG_SCHEMA_KEYS+=(MONGO_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(NGINX_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(MAGEPACK_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SELENIUM_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Node configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(NODE_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    # Both are read by `roll theme`. Optional rather than defaulted on purpose: an unset
    # ROLL_YARN_INSTEAD_OF_GULP means "decide per theme", which a 0/1 default would destroy.
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_NODE_PACKAGE_MANAGER); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_YARN_INSTEAD_OF_GULP); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Nginx configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(NGINX_TEMPLATE); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(NGINX_PUBLIC); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Magento specific
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ADMIN_AUTOLOGIN); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_MAGENTO_STATIC_CACHING); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    
    # Environment paths and directories
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_WEB_ROOT); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SYNC_IGNORE); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_CHOWN_DIR_LIST); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Extensions and customizations
    ROLL_CONFIG_SCHEMA_KEYS+=(ADD_PHP_EXT); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # New Relic configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_NEWRELIC); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ROLL_CONFIG_SCHEMA_KEYS+=(NEWRELIC_LICENSE_KEY); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(NEWRELIC_APP_NAME); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # Container configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_SHELL_CONTAINER); ROLL_CONFIG_SCHEMA_VALUES+=("string:php-fpm")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_SHELL_COMMAND); ROLL_CONFIG_SCHEMA_VALUES+=("string:bash")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_SHELL_DEBUG_CONTAINER); ROLL_CONFIG_SCHEMA_VALUES+=("string:php-debug")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_DEBUG_CONTAINER); ROLL_CONFIG_SCHEMA_VALUES+=("string:php-debug")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_DEBUG_COMMAND); ROLL_CONFIG_SCHEMA_VALUES+=("string:bash")
    ## Empty means `roll debug` works out the host the container reaches the IDE on
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_DEBUG_HOST); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_XDEBUG); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:0")
    ## PHP extensions `roll env up` adds with `roll add-php-ext` when it starts the containers
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_EXTRA_PHP_EXT); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ## Per-call switches passed in the environment, optional for the reason given at ROLL_ADVISORIES:
    ## a schema default would be exported over the value the caller set. USE_SHELL overrides
    ## ROLL_ENV_SHELL_COMMAND for one `roll shell`, ROLL_TAG_CACHE_TTL is the tag-cache lifetime in
    ## minutes (60 when unset, 0 refetches), ROLL_ENV_INIT_FORCE=1 lets env-init overwrite .env.roll.
    ROLL_CONFIG_SCHEMA_KEYS+=(USE_SHELL); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_TAG_CACHE_TTL); ROLL_CONFIG_SCHEMA_VALUES+=("integer:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_ENV_INIT_FORCE); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:optional")
    
    # Global service configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SERVICE_STARTPAGE); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SERVICE_PORTAINER); ROLL_CONFIG_SCHEMA_VALUES+=("boolean:1")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_SERVICE_DOMAIN); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    
    # XDebug configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(XDEBUG_CONNECT_BACK_HOST); ROLL_CONFIG_SCHEMA_VALUES+=("string:optional")
    ROLL_CONFIG_SCHEMA_KEYS+=(XDEBUG_VERSION); ROLL_CONFIG_SCHEMA_VALUES+=("string:debug")
    
    # System configuration
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_RESTART_POLICY); ROLL_CONFIG_SCHEMA_VALUES+=("string:always")
    ROLL_CONFIG_SCHEMA_KEYS+=(ROLL_IMAGE_REPOSITORY); ROLL_CONFIG_SCHEMA_VALUES+=("string:${ROLL_IMAGE_REPOSITORY_DEFAULT}")
}

## The env name becomes the Docker Compose project name, which only accepts lowercase alphanumerics,
## hyphens and underscores, starting with a letter or number. Every caller that accepts an env name
## validates it here so the rule cannot drift between commands.
ROLL_ENV_NAME_PATTERN='^[a-z0-9][a-z0-9_-]*$'
ROLL_ENV_NAME_RULE='lowercase alphanumeric characters, hyphens, and underscores, starting with a letter or number'

function isValidEnvName() {
    [[ "$1" =~ $ROLL_ENV_NAME_PATTERN ]]
}

## Validate configuration value against schema
function validateConfigValue() {
    local key="$1"
    local value="$2"
    getSchema "$key"
    local schema="$ROLL_SCHEMA"
    
    if [[ -z "$schema" ]]; then
        # Unknown configuration key - allow but advise. A key roll does not know is a property of
        # the project's committed .env.roll, so only a developer can resolve it.
        advisory "Unknown configuration key: $key"
        return 0
    fi
    
    local type="${schema%%:*}"
    local constraint="${schema##*:}"
    
    case "$type" in
        boolean)
            if [[ "$value" != "0" && "$value" != "1" ]]; then
                error "Configuration $key must be 0 or 1, got: $value"
                return 1
            fi
            ;;
        string)
            if [[ "$constraint" == "required" && -z "$value" ]]; then
                error "Configuration $key is required but empty"
                return 1
            fi
            if [[ "$key" == "ROLL_ENV_NAME" && -n "$value" ]] && ! isValidEnvName "$value"; then
                fatal "ROLL_ENV_NAME=\"$value\" is invalid: it becomes the Docker Compose project name, which must match ${ROLL_ENV_NAME_PATTERN} (${ROLL_ENV_NAME_RULE}). Note that the env name also prefixes every named volume, so renaming an existing environment orphans its old volumes and it comes up on an empty database."
            fi
            ;;
        integer)
            if ! [[ "$value" =~ ^[0-9]+$ ]]; then
                error "Configuration $key must be an integer, got: $value"
                return 1
            fi
            ;;
    esac
    
    return 0
}

## Set default value for configuration if not set
function setConfigDefault() {
    local key="$1"
    getSchema "$key"
    local schema="$ROLL_SCHEMA"
    
    if [[ -z "$schema" ]]; then
        return 0
    fi
    
    local constraint="${schema##*:}"
    
    # Skip if already set or no default available
    findConfigIndex "$key"
    if [[ $ROLL_CONFIG_INDEX -ge 0 || "$constraint" == "required" || "$constraint" == "optional" ]]; then
        return 0
    fi
    
    # Set default value
    ROLL_CONFIG_CACHE_KEYS+=("$key")
    ROLL_CONFIG_CACHE_VALUES+=("$constraint")
    export "$key"="$constraint"
}

## parseConfigLine <line>
## Splits a `KEY=value` line of a config file into ROLL_CONFIG_LINE_KEY and ROLL_CONFIG_LINE_VALUE,
## dropping a Windows line ending and one pair of surrounding quotes. Returns 1 for a line that is
## not an assignment, a comment included.
function parseConfigLine() {
    local line="${1%$'\r'}"

    if [[ ! "$line" =~ ^[[:space:]]*([A-Z_][A-Z0-9_]*)=(.*)$ ]]; then
        return 1
    fi
    ROLL_CONFIG_LINE_KEY="${BASH_REMATCH[1]}"
    ROLL_CONFIG_LINE_VALUE="${BASH_REMATCH[2]}"

    if [[ "$ROLL_CONFIG_LINE_VALUE" =~ ^\"(.*)\"$ ]] || [[ "$ROLL_CONFIG_LINE_VALUE" =~ ^\'(.*)\'$ ]]; then
        ROLL_CONFIG_LINE_VALUE="${BASH_REMATCH[1]}"
    fi
    return 0
}

## readConfigFileValue <file> <key>
## Sets ROLL_CONFIG_FILE_VALUE to the key's value in one config file, the last assignment winning as
## it does in a load, or to empty. Reads the file only: no validation, no defaults, no exports.
function readConfigFileValue() {
    local config_file="$1" key="$2" line

    ROLL_CONFIG_FILE_VALUE=""
    [[ -f "$config_file" ]] || return 0

    while IFS= read -r line || [[ -n "$line" ]]; do
        if parseConfigLine "$line" && [[ "$ROLL_CONFIG_LINE_KEY" == "$key" ]]; then
            ROLL_CONFIG_FILE_VALUE="$ROLL_CONFIG_LINE_VALUE"
        fi
    done < "$config_file"
    return 0
}

## Load configuration from file with validation
function loadConfigFromFile() {
    local config_file="$1"
    local validate_only="${2:-false}"
    local source_label="${3:-}"
    
    if [[ ! -f "$config_file" ]]; then
        error "Configuration file not found: $config_file"
        return 1
    fi
    
    # Check if already loaded
    if isFileLoaded "$config_file" && [[ "$validate_only" == "false" ]]; then
        return 0
    fi
    
    local line_num=0
    local errors=0
    local line
    
    while IFS= read -r line || [[ -n "$line" ]]; do
        line_num=$((line_num + 1))
        line="${line%$'\r'}"
        
        # Skip empty lines and comments
        [[ -z "$line" || "$line" =~ ^[[:space:]]*# ]] && continue
        
        if parseConfigLine "$line"; then
            local key="${ROLL_CONFIG_LINE_KEY}"
            local value="${ROLL_CONFIG_LINE_VALUE}"
            
            # Validate configuration
            if ! validateConfigValue "$key" "$value"; then
                error "Invalid configuration at $config_file:$line_num"
                errors=$((errors + 1))
                continue
            fi
            
            # Store in cache and export if not validation-only
            if [[ "$validate_only" == "false" ]]; then
                findConfigIndex "$key"
                if [[ $ROLL_CONFIG_INDEX -ge 0 ]]; then
                    # Update existing
                    ROLL_CONFIG_CACHE_VALUES[$ROLL_CONFIG_INDEX]="$value"
                else
                    # Add new
                    ROLL_CONFIG_CACHE_KEYS+=("$key")
                    ROLL_CONFIG_CACHE_VALUES+=("$value")
                fi
                export "$key"="$value"

                case "$source_label" in
                    global)
                        ROLL_GLOBAL_CONFIG_KEYS+=("$key")
                        ROLL_GLOBAL_CONFIG_VALUES+=("$value")
                        ;;
                    project)
                        ROLL_PROJECT_CONFIG_KEYS+=("$key")
                        ;;
                esac
            fi
            
        elif [[ "$line" =~ ^[[:space:]]*[^=]+$ ]]; then
            warning "Invalid configuration line at $config_file:$line_num: $line"
        fi
        
    done < "$config_file"
    
    if [[ $errors -gt 0 ]]; then
        return 1
    fi
    
    # Mark as loaded
    if [[ "$validate_only" == "false" ]]; then
        ROLL_CONFIG_LOADED_FILES+=("$config_file")
    fi
    
    return 0
}

## Load Roll environment configuration
function loadRollConfig() {
    local config_path="$1"
    
    if [[ -z "$config_path" ]]; then
        config_path="$(locateEnvPath 2>/dev/null)" || {
            error "Could not locate environment configuration"
            return 1
        }
    fi
    
    local config_file="$config_path/.env.roll"

    # A repeat load of the same project is a no-op. Loading it again would find every file already
    # read, so the record of what the project pins would stay empty and the version-pin fallbacks
    # would overwrite the pinned versions. A caller that rewrote .env.roll calls resetRollConfig first.
    if [[ -n "${ROLL_CONFIG_LOADED_PATH}" && "${ROLL_CONFIG_LOADED_PATH}" == "$config_path" ]]; then
        return 0
    fi
    resetRollConfig

    # Initialize schema if not done
    initConfigSchema

    # Load global configuration first from ROLL_HOME_DIR
    local global_config_loaded=0
    
    # Check for new-style global config file
    if [[ -f "${ROLL_HOME_DIR}/.env.roll" ]]; then
        if loadConfigFromFile "${ROLL_HOME_DIR}/.env.roll" "false" "global"; then
            global_config_loaded=1
        else
            warning "Failed to load global configuration from ${ROLL_HOME_DIR}/.env.roll"
        fi
    fi
    
    # Check for legacy global config file
    if [[ -f "${ROLL_HOME_DIR}/.env" ]]; then
        if loadConfigFromFile "${ROLL_HOME_DIR}/.env" "false" "global"; then
            global_config_loaded=1
        else
            warning "Failed to load global configuration from ${ROLL_HOME_DIR}/.env"
        fi
    fi
    
    # Load project-specific configuration (this will override global settings)
    if ! loadConfigFromFile "$config_file" "false" "project"; then
        return 1
    fi
    
    # Set OS-specific defaults
    case "${OSTYPE:-undefined}" in
        darwin*)
            setConfigValue "ROLL_ENV_SUBT" "darwin"
            ;;
        linux*)
            setConfigValue "ROLL_ENV_SUBT" "linux"
            
            # Check for WSL
            if grep -sqi microsoft /proc/sys/kernel/osrelease 2>/dev/null; then
                setConfigValue "ROLL_ENV_SUBT" "wsl"
            fi
            ;;
        *)
            error "Unsupported OSTYPE '${OSTYPE:-undefined}'"
            return 1
            ;;
    esac
    
    # Set system-specific exports
    export USER_ID="${UID}"
    export GROUP_ID="$(id -g)"
    export OSTYPE
    
    # Validate environment type before anything derives from it
    if ! assertValidEnvType; then
        return 1
    fi
    
    # Environment-type defaults first: they must see the variables still unset, so they can fill in
    # what this type needs without overriding what the project explicitly configured.
    applyEnvTypeDefaults
    
    # Schema literals fill whatever nothing else has set by now
    local i=0
    while [[ $i -lt ${#ROLL_CONFIG_SCHEMA_KEYS[@]} ]]; do
        setConfigDefault "${ROLL_CONFIG_SCHEMA_KEYS[$i]}"
        i=$((i + 1))
    done
    
    # Warn about unpinned versions of enabled services and fall back to the recommended value
    applyVersionPinFallbacks
    
    # Derived values last, once every input has its final value
    postProcessConfig

    ROLL_CONFIG_LOADED_PATH="$config_path"
    return 0
}

## resetRollConfig
##
## Forget the loaded configuration, so that the next loadRollConfig reads every file again. Call it
## before a deliberate reload, for example after a command rewrote .env.roll; without it a repeat
## load of the same project is a no-op. Every variable the loader exported is unset as well, so a
## key the reloaded files no longer set does not keep the value of the earlier load.
function resetRollConfig() {
    local i=0
    while [[ $i -lt ${#ROLL_CONFIG_CACHE_KEYS[@]} ]]; do
        unset "${ROLL_CONFIG_CACHE_KEYS[$i]}"
        i=$((i + 1))
    done
    i=0
    while [[ $i -lt ${#ROLL_CONFIG_DERIVED_KEYS[@]} ]]; do
        unset "${ROLL_CONFIG_DERIVED_KEYS[$i]}"
        i=$((i + 1))
    done

    ROLL_CONFIG_CACHE_KEYS=()
    ROLL_CONFIG_CACHE_VALUES=()
    ROLL_CONFIG_LOADED_FILES=()
    ROLL_GLOBAL_CONFIG_KEYS=()
    ROLL_GLOBAL_CONFIG_VALUES=()
    ROLL_PROJECT_CONFIG_KEYS=()
    ROLL_CONFIG_DERIVED_KEYS=()
    ROLL_MISSING_PINS=()
    ROLL_CONFIG_LOADED_PATH=""
}

## Set configuration value
function setConfigValue() {
    local key="$1"
    local value="$2"
    
    findConfigIndex "$key"
    if [[ $ROLL_CONFIG_INDEX -ge 0 ]]; then
        # Update existing
        ROLL_CONFIG_CACHE_VALUES[$ROLL_CONFIG_INDEX]="$value"
    else
        # Add new
        ROLL_CONFIG_CACHE_KEYS+=("$key")
        ROLL_CONFIG_CACHE_VALUES+=("$value")
    fi
    export "$key"="$value"
}

## The backup path written by the last writeEnvRollValue call, so callers can name it accurately -
## recomputing a timestamp afterwards can land a second later and report a file that does not exist.
ROLL_CONFIG_WRITE_BACKUP=""

## writeEnvRollValue <config file> <key> <value>
##
## Persist KEY=value in a .env.roll, after taking a timestamped backup.
##
## Three cases, in this order of preference:
##   1. an active `KEY=` line is rewritten in place, so the value keeps its position in the file and
##      whatever comment sits above it;
##   2. otherwise a commented `#KEY=` line is replaced, because the environment type templates ship
##      keys that way (`#OPENSEARCH_VERSION=2.19` in magento2's init.env) and appending a second
##      line would leave the file carrying two answers for one key;
##   3. otherwise the line is appended.
## Any further active line for the same key is dropped, since it would override the one just
## written - loadConfigFromFile takes the last occurrence.
##
## Done with a read/write loop rather than `sed -i`: the value goes through no pattern expansion, so
## one containing `/` or `&` cannot corrupt the file, and there is no BSD/GNU `-i` difference to
## work around.
function writeEnvRollValue() {
    local config_file="$1" key="$2" value="$3"
    local line="" tmp_file="" target=-1 i=0
    local lines=()

    if [[ ! -f "${config_file}" ]]; then
        error "Configuration file not found: ${config_file}"
        return 1
    fi

    ## The key is interpolated into the line-matching regex below, so anything that is not a plain
    ## variable name would match lines it has no business matching
    if [[ ! "${key}" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
        error "\"${key}\" is not a valid configuration key name."
        return 1
    fi

    ## One backup per roll invocation, not per write. A command that writes twice - the database
    ## distribution and then its version - would otherwise overwrite the pristine backup with the
    ## half-changed file, since both writes land in the same second and so produce the same name.
    ## The variable is process-local, so a value naming a backup of THIS file means the backup for
    ## this invocation has already been taken.
    if [[ "${ROLL_CONFIG_WRITE_BACKUP}" != "${config_file}.backup."* ]] \
        || [[ ! -f "${ROLL_CONFIG_WRITE_BACKUP}" ]]
    then
        ROLL_CONFIG_WRITE_BACKUP="${config_file}.backup.$(date +%Y%m%d_%H%M%S)"
        if ! cp -- "${config_file}" "${ROLL_CONFIG_WRITE_BACKUP}"; then
            error "Could not write a backup to ${ROLL_CONFIG_WRITE_BACKUP}"
            return 1
        fi
    fi

    while IFS= read -r line || [[ -n "${line}" ]]; do
        lines[${#lines[@]}]="${line}"
    done < "${config_file}"

    while [[ ${i} -lt ${#lines[@]} ]]; do
        if [[ "${lines[$i]}" =~ ^[[:space:]]*${key}= ]]; then
            target=${i}
            break
        fi
        i=$((i + 1))
    done

    if [[ ${target} -lt 0 ]]; then
        i=0
        while [[ ${i} -lt ${#lines[@]} ]]; do
            if [[ "${lines[$i]}" =~ ^[[:space:]]*#[[:space:]]*${key}= ]]; then
                target=${i}
                break
            fi
            i=$((i + 1))
        done
    fi

    tmp_file="$(mktemp "${TMPDIR:-/tmp}/roll-env-roll.XXXXXX")"

    ## One redirect around the whole loop rather than one append per line. The info below still
    ## reaches the terminal because the messaging helpers write to stderr.
    {
        i=0
        while [[ ${i} -lt ${#lines[@]} ]]; do
            if [[ ${i} -eq ${target} ]]; then
                printf '%s=%s\n' "${key}" "${value}"
            elif [[ "${lines[$i]}" =~ ^[[:space:]]*${key}= ]]; then
                info "Dropped a later duplicate ${key} line, which would have overridden this one"
            else
                printf '%s\n' "${lines[$i]}"
            fi
            i=$((i + 1))
        done

        if [[ ${target} -lt 0 ]]; then
            printf '%s=%s\n' "${key}" "${value}"
        fi
    } > "${tmp_file}"

    ## cp rather than mv: the destination keeps its inode, owner and permissions
    if ! cp -- "${tmp_file}" "${config_file}"; then
        error "Could not write ${config_file}; its previous content is in ${ROLL_CONFIG_WRITE_BACKUP}"
        rm -f -- "${tmp_file}"
        return 1
    fi

    rm -f -- "${tmp_file}"
    return 0
}

## Apply an environment-type default. Unlike setConfigDefault, which fills in the schema literal,
## this expresses "what this environment type needs unless the project said otherwise", so it must
## run BEFORE the schema loop and must never override a value the user actually wrote in
## .env.roll. A key already in the cache came from a config file, so it is left alone.
function setConfigDerived() {
    local key="$1"
    local value="$2"

    findConfigIndex "$key"
    if [[ $ROLL_CONFIG_INDEX -ge 0 ]]; then
        return 0
    fi

    setConfigValue "$key" "$value"
}

## Environment-type service defaults. These used to live at the bottom of postProcessConfig, where
## they could never take effect: the schema loop had already set every toggle to its literal, so
## the ${VAR:-1} fallbacks only ever saw a value that was present but zero. Running them here, on
## the still-unset variables, is what makes a magento2 project bring up Varnish, a search engine
## and RabbitMQ without having to spell out the toggles.
function applyEnvTypeDefaults() {
    ## Dragonfly and Valkey replace the redis service rather than run beside it. ROLL_REDIS defaults
    ## to 1 (here and in the schema), so a project that switched one of them on without also writing
    ## ROLL_REDIS=0 would trip the conflict check in env.cmd although it never asked for Redis.
    if [[ "${ROLL_DRAGONFLY:-0}" == "1" || "${ROLL_VALKEY:-0}" == "1" ]]; then
        setConfigDerived ROLL_REDIS 0
    fi

    if [[ "${ROLL_ENV_TYPE}" != "local" ]]; then
        setConfigDerived ROLL_NGINX 1
        setConfigDerived ROLL_DB 1
        setConfigDerived ROLL_REDIS 1
    fi

    if [[ "${ROLL_ENV_TYPE}" == "magento2" ]]; then
        setConfigDerived ROLL_VARNISH 1
        setConfigDerived ROLL_ELASTICSEARCH 1
        setConfigDerived ROLL_RABBITMQ 1
    fi

    ## DB_DISTRIBUTION_VERSION is the value the image tag is built from; MYSQL_VERSION and
    ## MARIADB_VERSION are the older per-distribution spellings. Derive from whichever matches the
    ## selected distribution, and only when that one was actually provided.
    findConfigIndex DB_DISTRIBUTION_VERSION
    if [[ $ROLL_CONFIG_INDEX -lt 0 ]]; then
        if [[ "${DB_DISTRIBUTION}" == "mysql" ]]; then
            [[ -n "${MYSQL_VERSION}" ]] && setConfigDerived DB_DISTRIBUTION_VERSION "${MYSQL_VERSION}"
        else
            [[ -n "${MARIADB_VERSION}" ]] && setConfigDerived DB_DISTRIBUTION_VERSION "${MARIADB_VERSION}"
        fi
    fi

    return 0
}

## The version a project is currently running for an unpinned key: the literal that used to be
## this key's schema default. It is deliberately NOT the environment type's init.env value - a
## project that never pinned the key has been running the schema default all along, so that is what
## must be written into .env.roll. Recommending init.env here would jump, for example, an existing
## magento2 project from Elasticsearch 7.17 to 8.11 on upgrade, which is precisely the silent
## version change this whole mechanism exists to prevent. New projects get init.env copied by
## env-init, so they never reach this path.
function getLegacyDefaultVersion() {
    local key="$1"

    case "$key" in
        PHP_VERSION) echo "8.1" ;;
        DB_DISTRIBUTION_VERSION) echo "10.4" ;;
        MYSQL_VERSION) echo "8.0" ;;
        MARIADB_VERSION) echo "10.4" ;;
        ELASTICSEARCH_VERSION) echo "7.17" ;;
        RABBITMQ_VERSION) echo "3.11" ;;
        REDIS_VERSION) echo "7.0" ;;
        DRAGONFLY_VERSION) echo "latest" ;;
        # Valkey has no history to preserve: it was added in this form, so an unpinned project gets
        # the newest major the images repository publishes
        VALKEY_VERSION) echo "9" ;;
        VARNISH_VERSION) echo "7.0" ;;
        OPENSEARCH_VERSION) echo "2.5" ;;
        # the mongodb fragment interpolated MONGODB_VERSION, a key the schema never defined, so
        # its own ":-7" literal is what actually ran - not the schema's unused 6.0
        MONGO_VERSION) echo "7" ;;
        NGINX_VERSION) echo "1.27" ;;
        MAGEPACK_VERSION) echo "2.3" ;;
        ROLL_SELENIUM_VERSION) echo "3.141.59" ;;
        NODE_VERSION) echo "18" ;;
        *) echo "" ;;
    esac
}

## The older per-distribution spelling that applyEnvTypeDefaults turns into DB_DISTRIBUTION_VERSION.
function dbDistributionVersionKey() {
    if [[ "${DB_DISTRIBUTION}" == "mysql" ]]; then
        echo "MYSQL_VERSION"
    else
        echo "MARIADB_VERSION"
    fi
}

## Look up a key's value in the global config files, if it was set there at all.
function getGlobalConfigValue() {
    local key="$1"
    local i=0

    while [[ $i -lt ${#ROLL_GLOBAL_CONFIG_KEYS[@]} ]]; do
        if [[ "${ROLL_GLOBAL_CONFIG_KEYS[$i]}" == "${key}" ]]; then
            echo "${ROLL_GLOBAL_CONFIG_VALUES[$i]}"
            return 0
        fi
        i=$((i + 1))
    done

    echo ""
    return 0
}

## The version an unpinned key is running RIGHT NOW, which is what has to be written into
## .env.roll. A value inherited from global config wins over the legacy literal: pinning the
## literal instead would change the image a project running on a global override already uses.
## DB_DISTRIBUTION_VERSION additionally accepts the older per-distribution spellings, because
## applyEnvTypeDefaults derives it from those and that has not happened yet when pins are collected.
function getRunningVersion() {
    local key="$1"
    local inherited=""

    inherited="$(getGlobalConfigValue "${key}")"

    if [[ -z "${inherited}" && "${key}" == "DB_DISTRIBUTION_VERSION" ]]; then
        inherited="$(getGlobalConfigValue "$(dbDistributionVersionKey)")"
    fi

    if [[ -n "${inherited}" ]]; then
        echo "${inherited}"
        return 0
    fi

    getLegacyDefaultVersion "${key}"
}

## Whether the project's own config file pins this key. DB_DISTRIBUTION_VERSION also counts as
## pinned when the project uses one of the older per-distribution spellings, which
## applyEnvTypeDefaults turns into it.
function isVersionPinned() {
    local key="$1"

    if containsElement "${key}" "${ROLL_PROJECT_CONFIG_KEYS[@]}"; then
        return 0
    fi

    if [[ "${key}" == "DB_DISTRIBUTION_VERSION" ]] && containsElement "$(dbDistributionVersionKey)" "${ROLL_PROJECT_CONFIG_KEYS[@]}"; then
        return 0
    fi

    return 1
}

## Every enabled service should have its version pinned in .env.roll. Previously an omitted pin
## silently resolved to a schema literal, so a project could change PHP or database version just by
## upgrading roll.
##
## In 0.8.0 this warns and falls back to the recommended value, so existing projects keep running
## the images they already ran. In 0.9.0 the fallback goes away and a missing pin becomes fatal.
## `roll config fix-pins` writes the recommended lines into .env.roll.
function collectMissingVersionPins() {
    ROLL_MISSING_PINS=()

    ## A pin is judged on the project's own .env.roll, never on the resolved value: global config is
    ## loaded into the same cache first, so a version in ~/.roll/.env would report as pinned while
    ## the project file stays empty and a teammate without that global resolves a different image.
    ## env.cmd never appends the php-fpm partial for the local type, so it needs no PHP or Node
    if [[ "${ROLL_ENV_TYPE}" != "local" ]]; then
        isVersionPinned PHP_VERSION || ROLL_MISSING_PINS+=(PHP_VERSION)
        isVersionPinned NODE_VERSION || ROLL_MISSING_PINS+=(NODE_VERSION)
    fi

    ## toggle:version pairs; the version is required only when its service is switched on
    local requirements=(
        "ROLL_NGINX:NGINX_VERSION"
        "ROLL_DB:DB_DISTRIBUTION_VERSION"
        "ROLL_REDIS:REDIS_VERSION"
        "ROLL_DRAGONFLY:DRAGONFLY_VERSION"
        "ROLL_VALKEY:VALKEY_VERSION"
        "ROLL_VARNISH:VARNISH_VERSION"
        "ROLL_ELASTICSEARCH:ELASTICSEARCH_VERSION"
        "ROLL_OPENSEARCH:OPENSEARCH_VERSION"
        "ROLL_RABBITMQ:RABBITMQ_VERSION"
        "ROLL_MONGODB:MONGO_VERSION"
        "ROLL_MAGEPACK:MAGEPACK_VERSION"
        "ROLL_SELENIUM:ROLL_SELENIUM_VERSION"
    )

    local i=0
    local toggle="" version_key="" toggle_value=""
    while [[ $i -lt ${#requirements[@]} ]]; do
        toggle="${requirements[$i]%%:*}"
        version_key="${requirements[$i]##*:}"
        toggle_value="${!toggle:-0}"

        if [[ "${toggle_value}" == "1" ]] && ! isVersionPinned "${version_key}"; then
            ROLL_MISSING_PINS+=("${version_key}")
        fi
        i=$((i + 1))
    done

    return 0
}

## Warn about unpinned versions and fall back to the recommended value so the environment still
## comes up exactly as it did before. Becomes a hard error in 0.9.0.
function applyVersionPinFallbacks() {
    collectMissingVersionPins

    if (( ${#ROLL_MISSING_PINS[@]} == 0 )); then
        return 0
    fi

    local i=0
    local key="" value=""
    ## Advisory rather than warning: this is about how the project is configured, which only a
    ## developer can fix in the committed .env.roll. Only the OUTPUT is suppressed — the loop below
    ## also calls setConfigValue(), so the versions this run uses are pinned either way.
    advisory "This ${ROLL_ENV_TYPE} environment enables services whose versions are not pinned."
    advisory "Roll is falling back to a built-in version, which means upgrading roll can silently"
    advisory "change which image this project runs. From 0.9.0 this will be an error."
    advisory "These are the versions the project is running right now - run \`roll config fix-pins\`"
    advisory "to write them into .env.roll, or add them by hand:"
    advisoryLine ""
    while [[ $i -lt ${#ROLL_MISSING_PINS[@]} ]]; do
        key="${ROLL_MISSING_PINS[$i]}"
        value="$(getRunningVersion "${key}")"
        advisoryLine "    ${key}=${value}"
        setConfigValue "${key}" "${value}"
        i=$((i + 1))
    done
    advisoryLine ""

    return 0
}

## Export a value postProcessConfig derived, and record it so resetRollConfig can unset it again.
function exportDerived() {
    export "$1"="$2"
    ROLL_CONFIG_DERIVED_KEYS+=("$1")
}

## Post-process configuration after loading
function postProcessConfig() {
    local nginx_template=""

    # Set PHP variant based on environment type
    if [[ "${ROLL_ENV_TYPE}" =~ ^magento ]] || [[ "${ROLL_ENV_TYPE}" =~ ^wordpress ]]; then
        exportDerived ROLL_SVC_PHP_VARIANT "-${ROLL_ENV_TYPE}"
    fi

    # Set Node.js variant
    if [[ "${NODE_VERSION}" != "0" ]]; then
        exportDerived ROLL_SVC_PHP_NODE "-node${NODE_VERSION}"
    fi

    # XDebug version configuration
    if [[ "${PHP_XDEBUG_3}" == "1" ]]; then
        exportDerived XDEBUG_VERSION "xdebug3"
    else
        exportDerived XDEBUG_VERSION "debug"
    fi

    # WSL XDebug host configuration
    if [[ "${ROLL_ENV_SUBT}" == "wsl" && -z "${XDEBUG_CONNECT_BACK_HOST}" ]]; then
        exportDerived XDEBUG_CONNECT_BACK_HOST "host.docker.internal"
    fi

    # On Linux the host agent socket is mounted at /run/host-services/ssh-auth.sock
    # (php-fpm.linux.yml). The php-fpm entrypoint gives www-data the host uid, and when SSH_AUTH_SOCK
    # points anywhere else it starts a socat proxy there, owned by www-data. A host uid of 1000 can
    # use the mounted socket directly; every other uid, and WSL, goes through the proxy at the
    # fragment's default, /tmp/ssh-auth.sock.
    if [[ "${ROLL_ENV_SUBT}" == "linux" && "${USER_ID}" == "1000" ]]; then
        exportDerived SSH_AUTH_SOCK_PATH_ENV "/run/host-services/ssh-auth.sock"
    fi

    # Bash history and SSH directories. Always exported, even when empty: the compose fragments
    # interpolate it unconditionally, and an unset variable makes docker compose warn.
    if [[ "${ROLL_ENV_TYPE}" != "local" ]]; then
        exportDerived CHOWN_DIR_LIST "/bash_history /home/www-data/.ssh ${ROLL_CHOWN_DIR_LIST:-}"
    else
        exportDerived CHOWN_DIR_LIST ""
    fi

    # Magento 1 specific configuration
    if [[ "${ROLL_ENV_TYPE}" == "magento1" ]]; then
        if [[ -f "${ROLL_ENV_PATH}/.modman/.basedir" ]]; then
            exportDerived NGINX_PUBLIC "/$(cat "${ROLL_ENV_PATH}/.modman/.basedir")"
        fi

        if [[ "${ROLL_MAGENTO_STATIC_CACHING}" == "1" ]]; then
            nginx_template="magento1.conf"
        else
            nginx_template="magento1-dev.conf"
        fi
    fi

    # Magento 2 specific configuration
    if [[ "${ROLL_ENV_TYPE}" == "magento2" ]]; then
        if [[ "${ROLL_MAGENTO_STATIC_CACHING}" == "1" ]]; then
            if [[ "${ROLL_ADMIN_AUTOLOGIN}" == "1" ]]; then
                nginx_template="magento2-autologin.conf"
            else
                nginx_template="magento2.conf"
            fi
        else
            if [[ "${ROLL_ADMIN_AUTOLOGIN}" == "1" ]]; then
                nginx_template="magento2-dev-autologin.conf"
            else
                nginx_template="magento2-dev.conf"
            fi
        fi
    fi

    # A template the project or the caller set wins. The compose fragments interpolate both for
    # every environment type, so they stay defined even when nothing derived a value.
    if [[ -z "${NGINX_TEMPLATE:-}" ]]; then
        exportDerived NGINX_TEMPLATE "${nginx_template}"
    fi
    if [[ -z "${NGINX_PUBLIC:-}" ]]; then
        exportDerived NGINX_PUBLIC ""
    fi
}

## Validate configuration file without loading
function validateConfig() {
    local config_file="$1"
    
    if [[ -z "$config_file" ]]; then
        config_file="$(locateEnvPath)/.env.roll"
    fi
    
    # Initialize schema if not done
    initConfigSchema
    
    loadConfigFromFile "$config_file" "true"
}

## Get configuration value
function getConfig() {
    local key="$1"
    local default_value="$2"
    
    findConfigIndex "$key"
    if [[ $ROLL_CONFIG_INDEX -ge 0 ]]; then
        echo "${ROLL_CONFIG_CACHE_VALUES[$ROLL_CONFIG_INDEX]}"
    elif [[ -n "${!key}" ]]; then
        echo "${!key}"
    else
        echo "${default_value}"
    fi
}

## Display configuration summary
function showConfig() {
    local filter="${1:-}"
    
    printf '\033[33m%s\033[0m\n' "Roll Configuration:"
    echo "Environment: ${ROLL_ENV_NAME:-<not set>} (${ROLL_ENV_TYPE:-<not set>})"
    echo "Platform: ${ROLL_ENV_SUBT:-<not set>}"
    
    # Show loaded configuration files
    if [[ ${#ROLL_CONFIG_LOADED_FILES[@]} -gt 0 ]]; then
        echo ""
        printf '\033[33m%s\033[0m\n' "Loaded configuration files:"
        local loaded_file
        for loaded_file in "${ROLL_CONFIG_LOADED_FILES[@]}"; do
            if [[ "$loaded_file" == "${ROLL_HOME_DIR}"/* ]]; then
                echo "  ${loaded_file} (global)"
            else
                echo "  ${loaded_file} (project)"
            fi
        done
    fi
    
    echo ""
    
    local i=0
    while [[ $i -lt ${#ROLL_CONFIG_CACHE_KEYS[@]} ]]; do
        local key="${ROLL_CONFIG_CACHE_KEYS[$i]}"
        local value="${ROLL_CONFIG_CACHE_VALUES[$i]}"
        
        if [[ -n "$filter" && ! "$key" =~ $filter ]]; then
            i=$((i + 1))
            continue
        fi
        
        printf "  %-30s = %s\n" "$key" "$value"
        i=$((i + 1))
    done
}

## inMemoryStoreToggleIsUnique <ROLL_REDIS> <ROLL_DRAGONFLY> <ROLL_VALKEY>
## True when at most one of the three is 1. All three fragments define the same compose service,
## `redis`, so enabling two would silently merge them into one container running the last image.
function inMemoryStoreToggleIsUnique() {
    local enabled=0 toggle=""

    for toggle in "$@"; do
        if [[ "${toggle}" == "1" ]]; then
            enabled=$((enabled + 1))
        fi
    done

    [[ ${enabled} -le 1 ]]
}

## Check for configuration conflicts
function checkConfigConflicts() {
    local errors=0
    
    # Redis, Dragonfly and Valkey all provide the one `redis` service
    if ! inMemoryStoreToggleIsUnique "$(getConfig ROLL_REDIS 0)" "$(getConfig ROLL_DRAGONFLY 0)" "$(getConfig ROLL_VALKEY 0)"; then
        error "Configuration conflict: at most one of ROLL_REDIS, ROLL_DRAGONFLY and ROLL_VALKEY can be enabled"
        errors=$((errors + 1))
    fi
    
    # Environment type specific validations
    if [[ "${ROLL_ENV_TYPE}" == "magento2" ]]; then
        if [[ "$(getConfig ROLL_ELASTICSEARCH 0)" == "1" && "$(getConfig ROLL_OPENSEARCH 0)" == "1" ]]; then
            warning "Both Elasticsearch and OpenSearch are enabled - this may cause conflicts"
        fi
    fi
    
    # Database distribution validation
    local db_dist="$(getConfig DB_DISTRIBUTION mariadb)"
    if [[ "$db_dist" != "mysql" && "$db_dist" != "mariadb" ]]; then
        error "DB_DISTRIBUTION must be either 'mysql' or 'mariadb', got: $db_dist"
        errors=$((errors + 1))
    fi
    
    [[ $errors -eq 0 ]]
}
