#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

if (( ${#ROLL_PARAMS[@]} == 0 )) || [[ "${ROLL_PARAMS[0]}" == "help" ]]; then
  source "${ROLL_DIR}/commands/usage.cmd"
fi

## Set ROLL_ENV_PATH and config_file for the project the working directory belongs to, or end the
## command when there is none.
function requireProject() {
  ROLL_ENV_PATH="$(locateEnvPath 2>/dev/null)" || fatal "Not in a Roll project directory"
  config_file="${ROLL_ENV_PATH}/.env.roll"
}

## requireProject, then load the project's configuration. Its output, the unpinned-versions
## advisory included, is dropped: the sub-commands report on the configuration themselves.
function requireProjectConfig() {
  requireProject
  loadRollConfig "${ROLL_ENV_PATH}" >/dev/null 2>&1 || fatal "Failed to load configuration from ${config_file}"
}

## printSchemaGroup <title> <key regex> [excluded key regex]
## Print the schema entries whose keys match the regex and not the exclusion.
function printSchemaGroup() {
  local title="$1" include="$2" exclude="${3:-}" i=0 key=""

  printf '\033[36m%s:\033[0m\n' "${title}"
  while [[ $i -lt ${#ROLL_CONFIG_SCHEMA_KEYS[@]} ]]; do
    key="${ROLL_CONFIG_SCHEMA_KEYS[$i]}"
    if [[ "$key" =~ $include ]] && [[ -z "$exclude" || ! "$key" =~ $exclude ]]; then
      printf "  %-30s %s\n" "$key" "${ROLL_CONFIG_SCHEMA_VALUES[$i]}"
    fi
    i=$((i + 1))
  done
}

## Fatal unless the service has an entry in the image catalog (utils/images.sh).
function assertImageService() {
  isImageService "$1" || fatal "Unknown service: $1. Available services: $(imageServiceSlugs | tr '\n' ' ')"
}

## Sub-command execution
case "${ROLL_PARAMS[0]}" in
    show)
        requireProjectConfig
        
        # Filter configuration if specified
        filter="${ROLL_PARAMS[1]:-}"
        showConfig "$filter"
        ;;
        
    validate)
        config_file="${ROLL_PARAMS[1]:-}"
        
        if [[ -z "$config_file" ]]; then
            ROLL_ENV_PATH="$(locateEnvPath 2>/dev/null)" \
                || fatal "No configuration file specified and not in a Roll project directory"
            config_file="${ROLL_ENV_PATH}/.env.roll"
        fi
        
        if [[ ! -f "$config_file" ]]; then
            fatal "Configuration file not found: $config_file"
        fi
        
        info "Validating configuration: $config_file"
        
        if validateConfig "$config_file"; then
            success "Configuration is valid"
            
            # Also check for conflicts if we can load the config
            if loadRollConfig "$(dirname "$config_file")" >/dev/null 2>&1; then
                if checkConfigConflicts; then
                    success "No configuration conflicts detected"
                else
                    fatal "Configuration conflicts detected (see above)"
                fi
            fi
        else
            fatal "Configuration validation failed"
        fi
        ;;
        
    conflicts)
        requireProjectConfig
        
        info "Checking for configuration conflicts..."
        
        if checkConfigConflicts; then
            success "No configuration conflicts detected"
        else
            fatal "Configuration conflicts detected (see above)"
        fi
        ;;
        
    schema)
        # Display configuration schema
        initConfigSchema
        
        printf '\033[33m%s\033[0m\n\n' "Roll Configuration Schema:"
        printSchemaGroup "Core Configuration" '^ROLL_ENV_(NAME|TYPE|SUBT)$'
        echo ""
        printSchemaGroup "Service Toggles" \
            '^ROLL_(NGINX|DB|REDIS|DRAGONFLY|VALKEY|VARNISH|ELASTICSEARCH|OPENSEARCH|ELASTICVUE|RABBITMQ|MONGODB|BROWSERSYNC|PUBLISH_PORTS|SELENIUM|TEST_DB|ALLURE|MAGEPACK|INCLUDE_GIT)' \
            '_VERSION$'
        echo ""
        printSchemaGroup "PHP/Node/Composer Configuration" \
            '^(PHP_|COMPOSER_|NODE_|XDEBUG)|^ROLL_(NODE_PACKAGE_MANAGER|YARN_INSTEAD_OF_GULP)$'
        echo ""
        printSchemaGroup "Database Configuration" '^(DB_|MYSQL_|MARIADB_)'
        echo ""
        printSchemaGroup "Service Version Configuration" '(_VERSION|_JAVA_OPTS)$' \
            '^(PHP_|DB_|MYSQL_|MARIADB_|NODE_|XDEBUG_|COMPOSER_)'
        echo ""
        printSchemaGroup "Traefik/Network Configuration" '^TRAEFIK_'
        ;;
        
    set)
        if [[ ${#ROLL_PARAMS[@]} -lt 3 ]]; then
            fatal "Usage: roll config set <key> <value>"
        fi
        
        key="${ROLL_PARAMS[1]}"
        value="${ROLL_PARAMS[2]}"
        
        # Validate the configuration value
        initConfigSchema
        if ! validateConfigValue "$key" "$value"; then
            fatal "Invalid value for $key: $value"
        fi
        
        requireProject
        
        ## Backs up, then rewrites the key in place, uncomments a commented one, or appends it -
        ## see writeEnvRollValue in utils/config.sh
        writeEnvRollValue "$config_file" "$key" "$value" || exit 1

        success "Configuration updated: ${key}=${value}"
        info "Backup created: ${ROLL_CONFIG_WRITE_BACKUP}"
        ;;
        
    get)
        if [[ ${#ROLL_PARAMS[@]} -lt 2 ]]; then
            fatal "Usage: roll config get <key> [default]"
        fi
        
        key="${ROLL_PARAMS[1]}"
        default_value="${ROLL_PARAMS[2]:-}"
        
        # Load configuration if in project directory
        if ROLL_ENV_PATH="$(locateEnvPath 2>/dev/null)"; then
            loadRollConfig "${ROLL_ENV_PATH}" >/dev/null 2>&1 \
                || fatal "Failed to load configuration from ${ROLL_ENV_PATH}/.env.roll"
        fi
        
        value="$(getConfig "$key" "$default_value")"
        echo "$value"
        ;;
        
    check-pins|fix-pins)
        ## check-pins reports; fix-pins writes. Both use the versions the project is running right
        ## now, so neither can change which images it runs. Unpinned versions warn from 0.8.0 and
        ## become an error in 0.9.0.
        ##
        ## No --dry-run flag: `config` is not on bin/roll's ROLL_CMD_ANYARGS list, so any
        ## dash-prefixed argument is rejected before this file is even sourced. check-pins is the
        ## read-only form.
        ## loadRollConfig populates ROLL_MISSING_PINS and then fills those variables in with the
        ## legacy defaults, so the list must be read from that load - re-collecting afterwards
        ## would always come back empty.
        requireProjectConfig

        if (( ${#ROLL_MISSING_PINS[@]} == 0 )); then
            success "Every enabled service already has its version pinned."
            exit 0
        fi

        if [[ "${ROLL_PARAMS[0]}" == "check-pins" ]]; then
            warning "${#ROLL_MISSING_PINS[@]} enabled service(s) have no version pin in ${config_file}:"
            i=0
            while [[ $i -lt ${#ROLL_MISSING_PINS[@]} ]]; do
                key="${ROLL_MISSING_PINS[$i]}"
                echo "    ${key}=$(getRunningVersion "${key}")"
                i=$((i + 1))
            done
            info "Run \`roll config fix-pins\` to write these into .env.roll."
            exit 1
        fi

        ## writeEnvRollValue takes one backup for the whole run and replaces a commented `#KEY=`
        ## line the environment type template shipped, rather than adding a second answer for it
        i=0
        while [[ $i -lt ${#ROLL_MISSING_PINS[@]} ]]; do
            key="${ROLL_MISSING_PINS[$i]}"
            value="$(getRunningVersion "${key}")"
            writeEnvRollValue "${config_file}" "${key}" "${value}" || exit 1
            success "Pinned ${key}=${value}"
            i=$((i + 1))
        done
        success "Wrote ${#ROLL_MISSING_PINS[@]} pin(s) to ${config_file}"
        info "Backup: ${ROLL_CONFIG_WRITE_BACKUP}"
        ;;

    versions)
        ## Read-only companion to `version`: with no argument it reports what this project pins,
        ## which needs no network; with a service it lists that service's published versions on
        ## stdout, one per line, so it can be piped. Everything explanatory goes to stderr via the
        ## messaging helpers, keeping stdout parseable.
        requireProjectConfig

        service="${ROLL_PARAMS[1]:-}"

        if [[ -z "${service}" ]]; then
            printf "\033[33m%s\033[0m\n" "Service versions pinned by ${config_file}:"
            echo ""
            showServiceVersions
            echo ""
            info "\`roll config version\` changes one; \`roll config versions <service>\` lists what is available."
            exit 0
        fi

        assertImageService "${service}"

        version_key="$(versionKeyForService "${service}")"
        current="$(getConfig "${version_key}" "")"

        case "$(imageCatalogField "${service}" source)" in
            phpnode)
                ## Node ships as a suffix on the PHP image's tag, so the list depends on the PHP
                ## version in effect - another PHP version's Node builds are tags this project
                ## cannot pull.
                php_version="$(getConfig PHP_VERSION "")"
                if [[ -z "${php_version}" ]]; then
                    error "NODE_VERSION depends on PHP_VERSION, which this project does not pin."
                    info "Pin it first with \`roll config version php <version>\`."
                    exit 1
                fi
                [[ -n "${current}" ]] && info "${version_key} is currently ${current} (Node builds of PHP ${php_version})"
                availableNodeVersions "${php_version}" || exit 1
                ;;
            registry)
                [[ -n "${current}" ]] && info "${version_key} is currently ${current}"
                availableServiceVersions "${service}" || exit 1
                ;;
            *)
                error "RollDev cannot list versions of $(imageCatalogField "${service}" image)."
                info "It is not published under \${ROLL_IMAGE_REPOSITORY}; set ${version_key} with \`roll config version ${service} <version>\`."
                exit 1
                ;;
        esac
        ;;

    version)
        ## Pick a service, pick one of the versions its image actually has, write it to .env.roll.
        ## The version list comes from the registry the environment pulls from, so it cannot go
        ## stale the way a list maintained in this repository would - see utils/images.sh.
        ##
        ## Positional arguments only: `config` is not on bin/roll's ROLL_CMD_ANYARGS list, so a
        ## dash-prefixed argument never reaches this file. The non-interactive form is
        ## `roll config version <service> <version>`.
        requireProjectConfig

        service="${ROLL_PARAMS[1]:-}"

        ## Choosing the service touches no network, so a machine that cannot reach the registry
        ## still gets this far and then fails about the registry rather than about the prompt.
        if [[ -z "${service}" ]]; then
            printf "\033[33m%s\033[0m\n" "Service versions pinned by ${config_file}:"
            echo ""
            showServiceVersions
            echo ""
            promptChoose service "roll config version <service> <version>" \
                "Which service's version do you want to change?" $(imageServiceSlugs)
        fi

        assertImageService "${service}"

        version_key="$(versionKeyForService "${service}")"
        version_source="$(imageCatalogField "${service}" source)"
        current="$(getConfig "${version_key}" "")"
        selected="${ROLL_PARAMS[2]:-}"

        if [[ -z "${selected}" ]]; then
            case "${version_source}" in
                phpnode)
                    php_version="$(getConfig PHP_VERSION "")"
                    if [[ -z "${php_version}" ]]; then
                        error "NODE_VERSION depends on PHP_VERSION, which this project does not pin."
                        info "Pin it first with \`roll config version php <version>\`."
                        exit 1
                    fi
                    available="$(availableNodeVersions "${php_version}")" || exit 1
                    ;;
                registry)
                    available="$(availableServiceVersions "${service}")" || exit 1
                    ;;
                *)
                    ## Selenium's tags are not enumerable (see utils/images.sh), so ask for one
                    info "RollDev cannot list versions of $(imageCatalogField "${service}" image); enter one yourself."
                    promptInput selected "roll config version ${service} <version>" \
                        "${version_key} (currently ${current:-unpinned}):" "${current}"
                    available=""
                    ;;
            esac

            if [[ -z "${selected}" ]]; then
                if [[ -z "${available}" ]]; then
                    fatal "No published versions found for ${service}."
                fi

                [[ -n "${current}" ]] && info "${version_key} is currently ${current}"
                promptChoose selected "roll config version ${service} <version>" \
                    "Which version of ${service} should ${ROLL_ENV_NAME} run?" ${available}
            fi
        fi

        ## The value becomes an image tag, so hold it to what a tag may look like. Checked before
        ## the registry lookup below so a malformed value is rejected on its own terms rather than
        ## first drawing a puzzling "not a published version" warning.
        if [[ ! "${selected}" =~ ^[0-9][0-9a-zA-Z._-]*$ ]]; then
            fatal "\"${selected}\" is not a valid version for ${version_key}."
        fi

        ## A version given on the command line is not checked the way a picked one is, so say when
        ## it is not a tag we know of - it may be brand new, or a typo, and only the person running
        ## the command can tell which.
        if [[ -n "${ROLL_PARAMS[2]:-}" && "${version_source}" == "registry" ]] \
            && available="$(availableServiceVersions "${service}" 2>/dev/null)" \
            && [[ -n "${available}" ]]
        then
            if ! containsElement "${selected}" ${available}; then
                warning "${selected} is not a published version of $(imageForService "${service}"); \`roll env up\` will fail if that tag does not exist."
            fi
        fi

        ## Switching distribution and switching version are one act here: the image name comes from
        ## DB_DISTRIBUTION and the tag from its version, so picking mysql on a mariadb project has
        ## to move both, or the project would ask for a mysql version of the mariadb image. The two
        ## database slugs also share one version key, so an unchanged version still means a change
        ## when the distribution moves - which is why this is settled before the no-op check.
        db_distribution=""
        switch_distribution=0
        if [[ "${service}" == "mysql" || "${service}" == "mariadb" ]]; then
            db_distribution="$(getConfig DB_DISTRIBUTION mariadb)"
            [[ "${service}" != "${db_distribution}" ]] && switch_distribution=1
        fi

        if [[ "${selected}" == "${current}" && ${switch_distribution} -eq 0 ]]; then
            success "${version_key} is already ${selected}; nothing to change."
            exit 0
        fi

        if [[ ${switch_distribution} -eq 1 ]]; then
            warning "This project runs ${db_distribution}; choosing ${service} switches DB_DISTRIBUTION as well."
            warning "The existing database volume was written by ${db_distribution} and ${service} will not read it."
            warning "Dump the database first, then recreate the volume (\`roll env down -v\`) and import it again."
            if ! promptConfirm "roll config set DB_DISTRIBUTION ${service}" "Switch DB_DISTRIBUTION to ${service}?"; then
                fatal "Cancelled; nothing was written."
            fi
            writeEnvRollValue "${config_file}" DB_DISTRIBUTION "${service}" || exit 1
            success "DB_DISTRIBUTION=${service}"
        fi

        writeEnvRollValue "${config_file}" "${version_key}" "${selected}" || exit 1

        success "${version_key}=${selected} (was ${current:-unpinned})"
        info "Backup: ${ROLL_CONFIG_WRITE_BACKUP}"

        toggle="$(imageCatalogField "${service}" toggle)"
        if [[ -n "${toggle}" ]] && [[ "$(getConfig "${toggle}" 0)" != "1" ]]; then
            warning "${service} is not enabled in this project; switch it on with \`roll config set ${toggle} 1\`."
            exit 0
        fi

        info "Apply it with \`roll env down && roll env up\`."
        case "${service}" in
            mariadb|mysql|elasticsearch|opensearch|mongodb)
                info "The ${service} data volume was written by the previous version; check that engine's upgrade path before starting it."
                ;;
        esac
        ;;

    *)
        fatal "Unknown config command: ${ROLL_PARAMS[0]}. Available commands: show, validate, conflicts, schema, set, get, version, versions, check-pins, fix-pins"
        ;;
esac 