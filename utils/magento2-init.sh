#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## This file holds the individual phases of `roll magento2-init`, extracted from the command file
## so each phase can be re-run on its own (e.g. from a project directory left behind by a failed
## run) instead of always restarting the whole scaffold from scratch. `commands/magento2-init.cmd`
## only orchestrates the call order; each function below relies on the globals the command sets
## (PROJECT_NAME, MAGENTO_VERSION, TARGET_DIR, ENV_FILE, the software version variables,
## USED_FALLBACK).

## Number of numbered progress steps a complete run prints, `[n/13]`.
M2INIT_STEP_COUNT=13

## How long each readiness wait polls and how often, in seconds.
M2INIT_POLL_INTERVAL=2
M2INIT_SERVICE_TIMEOUT=60
M2INIT_REDIS_TIMEOUT=30

## The admin URL path segment `setup:install --backend-frontname` configures.
M2INIT_ADMIN_FRONTNAME="shopmanager"

## m2initStep <number> <text> - print one numbered progress line
function m2initStep() {
    info "[$1/${M2INIT_STEP_COUNT}] $2"
}

## Phase: resolve version -- validate project name and Magento version arguments
function m2initValidateArguments() {
    ## Validate project name
    if [ -z "${PROJECT_NAME}" ]; then
        error "Project name is required."
        ## prints the command's help file and exits
        source "${ROLL_DIR}/commands/usage.cmd"
    fi

    ## Validate project name format
    if [[ ! "${PROJECT_NAME}" =~ ^[a-z0-9][a-z0-9-]*[a-z0-9]$|^[a-z0-9]$ ]]; then
        fatal "Project name should contain only lowercase letters, numbers, and hyphens, and must start and end with a letter or number."
    fi

    ## Validate Magento version format and minimum version (2.4.6+)
    if [[ ! "${MAGENTO_VERSION}" =~ ^2\.4(\.[6-9x]+)?(-p[0-9]+)?$ ]] && [[ ! "${MAGENTO_VERSION}" =~ ^2\.[5-9](\.[0-9x]+)?(-p[0-9]+)?$ ]]; then
        fatal "Invalid Magento version format. Supported formats: 2.4.6+, 2.4.7, 2.4.7-p3, 2.4.8, etc."
    fi

    ## Check minimum version requirement (2.4.6+)
    if [[ "${MAGENTO_VERSION}" =~ ^2\.4\.([0-5])($|-p) ]]; then
        fatal "Magento version ${MAGENTO_VERSION} is not supported. The minimum supported version is 2.4.6; for older versions install manually or upgrade to 2.4.6+."
    fi

    return 0
}

## Phase: resolve version -- get compatible software versions based on Magento version (2.4.6+ only)
## Sets: PHP_VERSION, DB_DISTRIBUTION_VERSION, ELASTICSEARCH_VERSION, OPENSEARCH_VERSION,
## REDIS_VERSION, VALKEY_VERSION, RABBITMQ_VERSION, VARNISH_VERSION, COMPOSER_VERSION, NODE_VERSION
## OPENSEARCH_VERSION is non-empty for the releases that run OpenSearch (2.4.8 and later), where
## ELASTICSEARCH_VERSION keeps the Elasticsearch version used as the install fallback. VALKEY_VERSION
## is non-empty for the releases whose requirements list Valkey instead of Redis (2.4.8 and later);
## m2initWriteEnvConfig then enables Valkey in place of Redis.
function m2initResolveSoftwareVersions() {
    local magento_version="$1"
    local base_version
    local patch_version=""

    ## Extract base version and patch version
    if [[ "${magento_version}" =~ ^([0-9]+\.[0-9]+\.[0-9x]+)(-p([0-9]+))?$ ]]; then
        base_version="${BASH_REMATCH[1]}"
        patch_version="${BASH_REMATCH[3]:-0}"
    else
        base_version="${magento_version}"
        patch_version="0"
    fi

    ## Defaults are the 2.4.6 requirements; the arms below override what differs
    PHP_VERSION="8.2"
    DB_DISTRIBUTION_VERSION="10.6"
    ELASTICSEARCH_VERSION="7.17"
    OPENSEARCH_VERSION=""
    REDIS_VERSION="7.0"
    VALKEY_VERSION=""
    RABBITMQ_VERSION="3.9"
    VARNISH_VERSION="7.1"
    COMPOSER_VERSION="2"
    NODE_VERSION="19"

    ## Version mapping based on Magento compatibility matrix (2.4.6+ only)
    case "${base_version}" in
        "2.4.9"*)
            PHP_VERSION="8.4"
            DB_DISTRIBUTION_VERSION="11.4"
            OPENSEARCH_VERSION="2.19"
            VALKEY_VERSION="9"
            RABBITMQ_VERSION="4.1"
            VARNISH_VERSION="7.7"
            ;;
        "2.4.8"*)
            PHP_VERSION="8.3"
            DB_DISTRIBUTION_VERSION="11.4"
            OPENSEARCH_VERSION="2.19"
            VALKEY_VERSION="8"
            RABBITMQ_VERSION="4.1"
            VARNISH_VERSION="7.7"
            ;;
        "2.4.7"*)
            PHP_VERSION="8.3"
            REDIS_VERSION="7.2"
            RABBITMQ_VERSION="3.13"
            if [[ "${patch_version}" -ge 6 ]]; then
                DB_DISTRIBUTION_VERSION="10.11"
                VARNISH_VERSION="7.7"
            else
                VARNISH_VERSION="7.5"
            fi
            ;;
        "2.4.6"*)
            if [[ "${patch_version}" -ge 8 ]]; then
                REDIS_VERSION="7.2"
                VARNISH_VERSION="7.5"
            fi
            ;;
        "2.4.x"|"2.4"*)
            ## Default to latest stable versions for 2.4.x
            PHP_VERSION="8.3"
            REDIS_VERSION="7.2"
            RABBITMQ_VERSION="3.13"
            VARNISH_VERSION="7.5"
            ;;
    esac

    info "Configured software versions for Magento ${magento_version}:"
    echo "  PHP: ${PHP_VERSION}"
    echo "  MariaDB: ${DB_DISTRIBUTION_VERSION}"
    if [[ -n "${OPENSEARCH_VERSION}" ]]; then
        echo "  Search Engine: OpenSearch ${OPENSEARCH_VERSION}"
    else
        echo "  Search Engine: Elasticsearch ${ELASTICSEARCH_VERSION}"
    fi
    if [[ -n "${VALKEY_VERSION}" ]]; then
        echo "  Valkey: ${VALKEY_VERSION}"
    else
        echo "  Redis: ${REDIS_VERSION}"
    fi
    echo "  RabbitMQ: ${RABBITMQ_VERSION}"
    echo "  Varnish: ${VARNISH_VERSION}"
    echo "  Composer: ${COMPOSER_VERSION}"
    echo "  Node.js: ${NODE_VERSION}"

    return 0
}

## Phase: create project -- resolve TARGET_DIR from PROJECT_NAME and the optional target directory
## Sets: TARGET_DIR
function m2initResolveTargetDir() {
    if [ -z "${TARGET_DIR}" ]; then
        TARGET_DIR="$(pwd)/${PROJECT_NAME}"
    else
        ## Handle relative paths and ensure absolute path
        if [[ "${TARGET_DIR}" != /* ]]; then
            TARGET_DIR="$(pwd)/${TARGET_DIR}"
        fi
        TARGET_DIR="${TARGET_DIR}/${PROJECT_NAME}"
    fi

    return 0
}

## Phase: create project -- create and enter the project directory
function m2initCreateProjectDirectory() {
    ## Check if target directory already exists
    if [ -d "${TARGET_DIR}" ]; then
        fatal "Directory ${TARGET_DIR} already exists."
    fi

    m2initStep 1 "Creating project directory..."
    mkdir -p "${TARGET_DIR}"
    cd "${TARGET_DIR}"

    return 0
}

## m2initReplaceEnvValue <key> <value>
## Rewrite an existing KEY=... line in ${ENV_FILE}; a file without the key is left as it is.
function m2initReplaceEnvValue() {
    sed_inplace "s/^${1}=.*/${1}=${2}/" "${ENV_FILE}"
}

## m2initDeleteEnvKey <key>
## Remove the KEY=... line from ${ENV_FILE}, if there is one.
function m2initDeleteEnvKey() {
    sed_inplace "/^${1}=/d" "${ENV_FILE}"
}

## m2initSetEnvValue <key> <value>
## Set KEY=value in ${ENV_FILE}, appending the line when the file has none. The plain
## m2initReplaceEnvValue calls in m2initWriteEnvConfig only rewrite keys the init.env template already
## carries, and fetchEnvInitFile prefers a user's own ~/.roll or project .roll/environments/magento2/init.env
## over the bundled one: a template written before Valkey existed has no ROLL_VALKEY line, so
## switching Redis off without this would leave no in-memory store running at all.
function m2initSetEnvValue() {
    local key="$1" value="$2"

    if grep -q "^${key}=" "${ENV_FILE}"; then
        m2initReplaceEnvValue "${key}" "${value}"
        return 0
    fi

    ## keep the appended line off the end of a last line that has no newline
    if [[ -s "${ENV_FILE}" && -n "$(tail -c 1 "${ENV_FILE}")" ]]; then
        echo "" >> "${ENV_FILE}"
    fi
    echo "${key}=${value}" >> "${ENV_FILE}"

    return 0
}

## Phase: write env -- run env-init and rewrite .env.roll with the resolved software versions
## Requires: PHP_VERSION, DB_DISTRIBUTION_VERSION, ELASTICSEARCH_VERSION, OPENSEARCH_VERSION,
## REDIS_VERSION, VALKEY_VERSION, RABBITMQ_VERSION, VARNISH_VERSION, COMPOSER_VERSION, NODE_VERSION
## (from m2initResolveSoftwareVersions)
## Sets: ENV_FILE
function m2initWriteEnvConfig() {
    m2initStep 3 "Initializing environment configuration..."
    "${ROLL_DIR}/bin/roll" env-init "${PROJECT_NAME}" magento2

    ## Update .env.roll with version-specific software versions
    m2initStep 4 "Updating environment with compatible software versions..."
    ENV_FILE="${TARGET_DIR}/.env.roll"

    m2initReplaceEnvValue PHP_VERSION "${PHP_VERSION}"
    m2initReplaceEnvValue DB_DISTRIBUTION_VERSION "${DB_DISTRIBUTION_VERSION}"
    m2initReplaceEnvValue COMPOSER_VERSION "${COMPOSER_VERSION}"
    m2initReplaceEnvValue NODE_VERSION "${NODE_VERSION}"
    m2initReplaceEnvValue RABBITMQ_VERSION "${RABBITMQ_VERSION}"
    m2initReplaceEnvValue VARNISH_VERSION "${VARNISH_VERSION}"

    ## Handle search engine configuration (OpenSearch vs Elasticsearch)
    if [[ -n "${OPENSEARCH_VERSION}" ]]; then
        ## Use OpenSearch for newer Magento versions (2.4.8+); Elasticsearch stays the install fallback
        m2initReplaceEnvValue ROLL_ELASTICSEARCH 0
        m2initReplaceEnvValue ROLL_OPENSEARCH 1
        ## Replace ELASTICSEARCH_VERSION with OPENSEARCH_VERSION
        sed_inplace "s/^ELASTICSEARCH_VERSION=.*/OPENSEARCH_VERSION=${OPENSEARCH_VERSION}/" "${ENV_FILE}"
        echo "  OpenSearch: ${OPENSEARCH_VERSION} (primary)"
        echo "  Elasticsearch: ${ELASTICSEARCH_VERSION} (fallback)"
    else
        ## Use Elasticsearch for older versions
        m2initReplaceEnvValue ROLL_ELASTICSEARCH 1
        m2initReplaceEnvValue ROLL_OPENSEARCH 0
        m2initReplaceEnvValue ELASTICSEARCH_VERSION "${ELASTICSEARCH_VERSION}"
        ## Ensure OpenSearch version is not present
        m2initDeleteEnvKey OPENSEARCH_VERSION
    fi

    ## In-memory store: Valkey where the release's requirements list it (2.4.8+), Redis before that.
    ## Both run as the `redis` service, so the setup:install flags below are the same either way.
    m2initReplaceEnvValue ROLL_DRAGONFLY 0
    m2initDeleteEnvKey DRAGONFLY_VERSION
    if [[ -n "${VALKEY_VERSION}" ]]; then
        m2initReplaceEnvValue ROLL_REDIS 0
        m2initSetEnvValue ROLL_VALKEY 1
        m2initSetEnvValue VALKEY_VERSION "${VALKEY_VERSION}"
        m2initDeleteEnvKey REDIS_VERSION
    else
        m2initReplaceEnvValue ROLL_REDIS 1
        m2initReplaceEnvValue ROLL_VALKEY 0
        m2initReplaceEnvValue REDIS_VERSION "${REDIS_VERSION}"
        m2initDeleteEnvKey VALKEY_VERSION
    fi

    return 0
}

## Phase: install -- sign the SSL certificate for the project
function m2initSignCertificate() {
    m2initStep 5 "Signing SSL certificate..."
    "${ROLL_DIR}/bin/roll" sign-certificate "${PROJECT_NAME}.test"

    return 0
}

## m2initWaitFor <timeout seconds> <command> [args...]
## Poll the command every M2INIT_POLL_INTERVAL seconds until it succeeds (0) or the timeout runs
## out (1), printing a progress dot per attempt on the line the caller started.
function m2initWaitFor() {
    local remaining="$1"
    shift

    while [ "${remaining}" -gt 0 ]; do
        if "$@"; then
            echo "✅ Ready"
            return 0
        fi
        echo -n "."
        sleep "${M2INIT_POLL_INTERVAL}"
        remaining=$((remaining - M2INIT_POLL_INTERVAL))
    done

    ## end the dotted progress line so the error that follows starts on its own line
    echo ""
    return 1
}

function m2initDatabaseReady() {
    "${ROLL_DIR}/bin/roll" db connect -e "SELECT 1;" >/dev/null 2>&1
}

## m2initSearchPortOpen <host> <port>
function m2initSearchPortOpen() {
    "${ROLL_DIR}/bin/roll" cli bash -c "timeout 5 bash -c '</dev/tcp/${1}/${2}'" 2>/dev/null
}

## m2initSearchReady <host> <port> - the port accepts connections and the cluster answers over HTTP
function m2initSearchReady() {
    m2initSearchPortOpen "$1" "$2" \
        && "${ROLL_DIR}/bin/roll" cli curl -f -s "http://${1}:${2}/_cluster/health" >/dev/null 2>&1
}

function m2initRedisReady() {
    "${ROLL_DIR}/bin/roll" redis ping 2>/dev/null | grep -q PONG
}

## Phase: install -- start the environment and wait for db/search/redis to become ready
## Requires: ENV_FILE
function m2initStartEnvironment() {
    local search_host="elasticsearch"
    local search_port="9200"

    m2initStep 6 "Starting project environment..."
    "${ROLL_DIR}/bin/roll" env up

    ## Wait for services to be ready
    m2initStep 7 "Waiting for services to be ready..."
    info "Checking service status..."

    ## Wait for database to be ready
    echo -n "Waiting for database... "
    if ! m2initWaitFor "${M2INIT_SERVICE_TIMEOUT}" m2initDatabaseReady; then
        fatal "Database not ready after ${M2INIT_SERVICE_TIMEOUT} seconds"
    fi

    ## Wait for search engine to be ready
    echo -n "Waiting for search engine... "

    ## Determine search engine host from the environment file, which says which service is enabled
    if grep -q "^ROLL_OPENSEARCH=1" "${ENV_FILE}" 2>/dev/null; then
        search_host="opensearch"
        echo -n "(OpenSearch) "
    else
        echo -n "(Elasticsearch) "
    fi

    if ! m2initWaitFor "${M2INIT_SERVICE_TIMEOUT}" m2initSearchReady "${search_host}" "${search_port}"; then
        error "Search engine not ready after ${M2INIT_SERVICE_TIMEOUT} seconds"
        info "Checking ${search_host}:${search_port}"
        m2initSearchPortOpen "${search_host}" "${search_port}" || warning "Port not accessible"
        fatal "Make sure the ${search_host} service is running with 'roll env up'"
    fi

    ## Wait for Redis to be ready
    echo -n "Waiting for Redis/Valkey... "
    if ! m2initWaitFor "${M2INIT_REDIS_TIMEOUT}" m2initRedisReady; then
        fatal "Redis/Valkey not ready after ${M2INIT_REDIS_TIMEOUT} seconds"
    fi

    success "All services are ready!"

    return 0
}

## Phase: install -- create the Magento project via composer inside the container
function m2initInstallMagentoSource() {
    local meta_package="magento/project-community-edition"

    m2initStep 8 "Setting up Magento project files..."

    info "This process requires Magento Marketplace credentials."
    info "If you haven't configured them globally, you'll be prompted during composer install."

    ## Create project using composer inside container
    "${ROLL_DIR}/bin/roll" cli bash -c "
        set -e

        echo 'Creating Magento project with composer...'
        composer create-project --repository-url=https://repo.magento.com/ \\
            '${meta_package}' /tmp/${PROJECT_NAME} '${MAGENTO_VERSION}'

        echo 'Moving files to web root...'
        rsync -a /tmp/${PROJECT_NAME}/ /var/www/html/
        rm -rf /tmp/${PROJECT_NAME}/

        echo 'Setting proper file permissions...'
        find /var/www/html -type f -exec chmod 644 {} \\;
        find /var/www/html -type d -exec chmod 755 {} \\;
        chmod u+x /var/www/html/bin/magento
    "

    return 0
}

## m2initSelectSearchOptions <opensearch|elasticsearch7>
## Sets: M2INIT_SEARCH_OPTIONS, the setup:install flags that point Magento at the search service.
## Both services answer on the host named after the engine, port 9200, without authentication.
function m2initSelectSearchOptions() {
    case "$1" in
        opensearch)
            M2INIT_SEARCH_OPTIONS=(
                --search-engine=opensearch
                --opensearch-host=opensearch
                --opensearch-port=9200
                --opensearch-index-prefix=magento2
                --opensearch-enable-auth=0
                --opensearch-timeout=15
            )
            ;;
        elasticsearch7)
            M2INIT_SEARCH_OPTIONS=(
                --search-engine=elasticsearch7
                --elasticsearch-host=elasticsearch
                --elasticsearch-port=9200
                --elasticsearch-index-prefix=magento2
                --elasticsearch-enable-auth=0
                --elasticsearch-timeout=15
            )
            ;;
    esac
}

## m2initSearchEngineParams - the selected search flags laid out for the install log
function m2initSearchEngineParams() {
    local option="" out="" separator=""

    for option in "${M2INIT_SEARCH_OPTIONS[@]}"; do
        out="${out}${separator}"$'\n'"            ${option}"
        separator=" \\"
    done

    printf '%s' "${out}"
}

## m2initInstallCommand - the bin/magento setup:install command line for the selected search flags
## The db, amqp and admin credentials are the ones the environment's own db and rabbitmq services
## are created with; they exist only inside the local project network.
function m2initInstallCommand() {
    local option="" out="bin/magento setup:install"
    local options=(
        --backend-frontname="${M2INIT_ADMIN_FRONTNAME}"
        --amqp-host=rabbitmq
        --amqp-port=5672
        --amqp-user=guest
        --amqp-password=guest
        --db-host=db
        --db-name=magento
        --db-user=magento
        --db-password=magento
        "${M2INIT_SEARCH_OPTIONS[@]}"
        --http-cache-hosts=varnish:80
        --session-save=redis
        --session-save-redis-host=redis
        --session-save-redis-port=6379
        --session-save-redis-db=2
        --session-save-redis-max-concurrency=20
        --cache-backend=redis
        --cache-backend-redis-server=redis
        --cache-backend-redis-db=0
        --cache-backend-redis-port=6379
        --page-cache=redis
        --page-cache-redis-server=redis
        --page-cache-redis-db=1
        --page-cache-redis-port=6379
    )

    for option in "${options[@]}"; do
        out="${out} \\"$'\n'"                ${option}"
    done

    printf '%s' "${out}"
}

## Phase: install -- run bin/magento setup:install, with a fallback to Elasticsearch 7 if the
## configured search engine fails
## Requires: ENV_FILE
## Sets: USED_FALLBACK
function m2initSetupMagento() {
    local engine="elasticsearch7" search_params="" install_command="" fallback_command=""
    local opensearch_version=""

    m2initStep 9 "Installing Magento application..."

    ## Determine the search engine from the environment configuration
    info "Configuring search engine parameters..."
    if grep -q "^ROLL_OPENSEARCH=1" "${ENV_FILE}" 2>/dev/null; then
        ## OpenSearch configuration for Magento 2.4.8+
        engine="opensearch"
        opensearch_version="$(grep "^OPENSEARCH_VERSION=" "${ENV_FILE}" | cut -d'=' -f2)"
        info "Using OpenSearch ${opensearch_version:-2.19} for Magento 2.4.8+"
    else
        ## Elasticsearch configuration for Magento 2.4.6-2.4.7
        info "Using Elasticsearch ${ELASTICSEARCH_VERSION}"
    fi

    m2initSelectSearchOptions "${engine}"
    search_params="$(m2initSearchEngineParams)"
    install_command="$(m2initInstallCommand)"

    ## Install Magento with fallback mechanism
    info "Attempting Magento installation with configured search engine..."

    if ! "${ROLL_DIR}/bin/roll" cli bash -c "
        set -e

        echo 'Installing Magento application...'
        echo 'Search engine parameters:'
        echo '${search_params}'
        ${install_command}
    "; then
        warning "Primary search engine installation failed, trying fallback to Elasticsearch..."

        ## Fallback to Elasticsearch 7
        m2initSelectSearchOptions elasticsearch7
        fallback_command="$(m2initInstallCommand)"

        "${ROLL_DIR}/bin/roll" cli bash -c "
            set -e

            echo 'Retrying with Elasticsearch 7 fallback...'
            ${fallback_command}
        "

        success "Installation completed with Elasticsearch fallback"
        USED_FALLBACK=1
    else
        success "Installation completed with configured search engine"
        USED_FALLBACK=0
    fi

    return 0
}

## Phase: install -- configure base URLs, cache settings and developer mode
## Requires: ENV_FILE, USED_FALLBACK
function m2initConfigureMagento() {
    m2initStep 10 "Configuring Magento application..."

    ## Configure Magento
    "${ROLL_DIR}/bin/roll" cli bash -c "
        set -e

        echo 'Configuring base URLs...'
        bin/magento config:set --lock-env web/unsecure/base_url \\
            \"https://app.${PROJECT_NAME}.test/\"

        bin/magento config:set --lock-env web/secure/base_url \\
            \"https://app.${PROJECT_NAME}.test/\"

        bin/magento config:set --lock-env web/secure/offloader_header X-Forwarded-Proto
        bin/magento config:set --lock-env web/secure/use_in_frontend 1
        bin/magento config:set --lock-env web/secure/use_in_adminhtml 1
        bin/magento config:set --lock-env web/seo/use_rewrites 1

        echo 'Configuring cache settings...'
        bin/magento config:set --lock-env system/full_page_cache/caching_application 2
        bin/magento config:set --lock-env system/full_page_cache/ttl 604800
        bin/magento config:set --lock-env catalog/search/enable_eav_indexer 1
        bin/magento config:set --lock-env dev/static/sign 0

        echo 'Setting developer mode...'
        bin/magento deploy:mode:set -s developer
        bin/magento cache:disable block_html full_page
    "

    ## Configure search engine post-installation for OpenSearch fallback scenarios
    if [[ "${USED_FALLBACK}" == "1" ]] && grep -q "^ROLL_OPENSEARCH=1" "${ENV_FILE}" 2>/dev/null; then
        info "Installation used Elasticsearch fallback, but OpenSearch is configured for runtime."
        info "You can configure OpenSearch manually later with:"
        echo "  bin/magento config:set catalog/search/engine opensearch"
        echo "  bin/magento config:set catalog/search/opensearch_server_hostname opensearch"
        echo "  bin/magento config:set catalog/search/opensearch_server_port 9200"
    fi

    return 0
}

## Phase: install -- run initial indexing
function m2initReindexMagento() {
    m2initStep 11 "Running initial indexing..."
    "${ROLL_DIR}/bin/roll" cli bash -c "
        bin/magento indexer:reindex
        bin/magento cache:flush
    "

    return 0
}

## Check if version is 2.4.8 or higher
function m2initIsMagento248OrHigher() {
    local version="$1"
    local base_version

    ## Extract base version (remove patch info)
    if [[ "${version}" =~ ^([0-9]+\.[0-9]+\.[0-9x]+) ]]; then
        base_version="${BASH_REMATCH[1]}"
    else
        base_version="${version}"
    fi

    ## Check if version is 2.4.8+ or 2.4.x (which defaults to latest)
    case "${base_version}" in
        "2.4.x"|"2.4.9"*|"2.4.8"*)
            return 0  # true
            ;;
        *)
            return 1  # false
            ;;
    esac
}

## Phase: install -- create the admin user and configure 2FA
##
## One container script for every supported version. Only the 2FA provider setup differs: 2.4.8+
## hits Adobe Commerce core issue #39836 (the DuoSecurity provider array handling), so force_providers
## is set without --lock-env, the DI container is compiled so the TFA commands exist, and
## setup:upgrade runs afterwards; 2.4.6-2.4.7 set the locked provider and the secret directly.
function m2initCreateAdminUser() {
    local tfa_heading="" tfa_commands="" credentials_note=""

    m2initStep 12 "Creating admin user and configuring 2FA..."

    if m2initIsMagento248OrHigher "${MAGENTO_VERSION}"; then
        info "Detected Magento 2.4.8+ - using workaround for 2FA configuration issue"
        info "(Adobe Commerce core issue #39836 - DuoSecurity provider array handling)"

        tfa_heading="            # Configure 2FA - using workaround for 2.4.8+ core bug
            echo 'Configuring 2FA (using 2.4.8+ workaround)...'"
        tfa_commands="            # Step 1: Set 2FA provider without --lock-env to avoid array storage bug
            echo 'Setting 2FA provider (step 1/4)...'
            bin/magento config:set twofactorauth/general/force_providers google

            ## Step 2: Run DI compile to ensure TFA commands are available
            echo 'Compiling DI container (step 2/4)...'
            bin/magento setup:di:compile --quiet

            ## Step 3: Set the TFA secret
            echo 'Setting 2FA secret (step 3/4)...'
            bin/magento security:tfa:google:set-secret \"\${ADMIN_USER}\" \"\${TFA_SECRET}\"

            ## Step 4: Run setup:upgrade to ensure all configs are applied
            echo 'Running setup upgrade (step 4/4)...'
            bin/magento setup:upgrade --keep-generated"
        credentials_note="

Note: This installation used the 2.4.8+ workaround for Adobe Commerce core issue #39836"
    else
        ## Standard 2FA setup for Magento 2.4.6-2.4.7
        tfa_heading="            # Configure 2FA - standard method for 2.4.6-2.4.7
            echo 'Configuring 2FA...'"
        tfa_commands="            bin/magento config:set --lock-env twofactorauth/general/force_providers google
            bin/magento security:tfa:google:set-secret \"\${ADMIN_USER}\" \"\${TFA_SECRET}\""
    fi

    "${ROLL_DIR}/bin/roll" cli bash -c "
            set -e

            ## Generate admin credentials
            ADMIN_PASS=\"\$(pwgen -n1 16)\"
            ADMIN_USER=admin

            echo 'Creating admin user...'
            bin/magento admin:user:create \\
                --admin-password=\"\${ADMIN_PASS}\" \\
                --admin-user=\"\${ADMIN_USER}\" \\
                --admin-firstname=\"Local\" \\
                --admin-lastname=\"Admin\" \\
                --admin-email=\"\${ADMIN_USER}@example.com\"

            echo \"Admin Username: \${ADMIN_USER}\"
            echo \"Admin Password: \${ADMIN_PASS}\"

${tfa_heading}
            TFA_SECRET=\$(python3 -c \"import base64; print(base64.b32encode('\$(pwgen -A1 128)'.encode()).decode().strip('='))\")
            OTPAUTH_URL=\$(printf \"otpauth://totp/%s%%3Alocaladmin%%40example.com?issuer=%s&secret=%s\" \\
                \"app.${PROJECT_NAME}.test\" \"app.${PROJECT_NAME}.test\" \"\${TFA_SECRET}\"
            )

${tfa_commands}

            echo \"2FA Setup URL: \${OTPAUTH_URL}\"
            echo \"2FA Backup Codes:\"
            oathtool -s 30 -w 10 --totp --base32 \"\${TFA_SECRET}\"

            ## Generate QR code
            segno \"\${OTPAUTH_URL}\" -s 4 -o \"pub/media/\${ADMIN_USER}-totp-qr.png\"
            QR_URL=\"https://app.${PROJECT_NAME}.test/media/\${ADMIN_USER}-totp-qr.png?t=\$(date +%s)\"
            echo \"QR Code URL: \${QR_URL}\"

            ## Save credentials to file for user reference
            cat > /var/www/html/admin-credentials.txt << EOL
Magento Admin Credentials
========================
Username: \${ADMIN_USER}
Password: \${ADMIN_PASS}
2FA Setup URL: \${OTPAUTH_URL}
QR Code URL: \${QR_URL}

Admin Panel: https://app.${PROJECT_NAME}.test/${M2INIT_ADMIN_FRONTNAME}/
Frontend: https://app.${PROJECT_NAME}.test/

Generated on: \$(date)${credentials_note}
EOL

            echo 'Admin credentials saved to admin-credentials.txt'
        "

    return 0
}

## Print the final summary shown after a successful run
## Requires: USED_FALLBACK, OPENSEARCH_VERSION
function m2initPrintSummary() {
    local search_label="Elasticsearch" search_host="elasticsearch"
    if [[ -n "${OPENSEARCH_VERSION}" ]]; then
        search_label="OpenSearch"
        search_host="opensearch"
    fi
    local lines=(
        "Magento 2 project '${PROJECT_NAME}' has been successfully created!"
        ""
        "Access URLs:"
        "   Frontend: https://app.${PROJECT_NAME}.test/"
        "   Admin:    https://app.${PROJECT_NAME}.test/${M2INIT_ADMIN_FRONTNAME}/"
        "   RabbitMQ: https://rabbitmq.${PROJECT_NAME}.test/"
        "   ${search_label}: https://${search_host}.${PROJECT_NAME}.test/"
        ""
        "Project Location:"
        "   ${TARGET_DIR}"
        ""
        "Admin Credentials:"
        "   Check the file: admin-credentials.txt in your project root"
        ""
        "Next Steps:"
        "   1. Navigate to your project: cd ${TARGET_DIR}"
        "   2. Access the shell: roll shell"
        "   3. Open your browser to: https://app.${PROJECT_NAME}.test/"
    )

    m2initStep 13 "Finalizing setup..."

    if [[ "${USED_FALLBACK}" == "1" ]]; then
        lines+=(
            ""
            "Installation Note:"
            "   Installation used Elasticsearch fallback due to OpenSearch connectivity issues"
            "   OpenSearch is configured in your environment for future use"
            "   Check the manual configuration commands shown above to switch to OpenSearch"
        )
    fi

    lines+=(
        ""
        "To destroy this environment:"
        "   roll env down -v"
    )

    boxsuccess "${lines[@]}"

    return 0
}
