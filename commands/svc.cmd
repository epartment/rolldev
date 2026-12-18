#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

source "${ROLL_DIR}/utils/install.sh"
assertRollDevInstall
assertDockerRunning

if (( ${#ROLL_PARAMS[@]} == 0 )) || [[ "${ROLL_PARAMS[0]}" == "help" ]]; then
  ## Do NOT re-invoke `roll svc --help` here. `svc` is on roll's ROLL_CMD_ANYARGS list, so roll's
  ## own parser stops at --help and passes it through to this script with ROLL_PARAMS empty -
  ## re-invoking roll lands right back on this branch and forks until killed.
  source "${ROLL_DIR}/commands/usage.cmd"
fi

## allow return codes from sub-process to bubble up normally
trap '' ERR

loadGlobalServiceConfig
if [[ -z "${ROLL_IMAGE_REPOSITORY:-}" ]]; then
    setConfigDefault ROLL_IMAGE_REPOSITORY
fi
ROLL_SERVICE_DOMAIN="$(rollServiceDomain)"
export ROLL_SERVICE_DOMAIN

## Traefik's TLS configuration: the global service certificate as the default, plus every
## certificate under ~/.roll/ssl/certs (as mounted at /etc/ssl/certs in the traefik container).
function writeTraefikDynamicConfig() {
    local target="$1" cert name
    {
        printf 'tls:\n  stores:\n    default:\n      defaultCertificate:\n'
        printf '        certFile: /etc/ssl/certs/%s.crt.pem\n' "${ROLL_SERVICE_DOMAIN}"
        printf '        keyFile: /etc/ssl/certs/%s.key.pem\n' "${ROLL_SERVICE_DOMAIN}"
        printf '  certificates:\n'
        for cert in "${ROLL_SSL_DIR}/certs/"*.crt.pem; do
            [[ -f "${cert}" ]] || continue
            name="${cert##*/}"
            name="${name%.crt.pem}"
            printf '    - certFile: /etc/ssl/certs/%s.crt.pem\n      keyFile: /etc/ssl/certs/%s.key.pem\n' \
                "${name}" "${name}"
        done
    } > "${target}"
}

## configure docker-compose files
DOCKER_COMPOSE_ARGS=()

DOCKER_COMPOSE_ARGS+=("-f")
DOCKER_COMPOSE_ARGS+=("${ROLL_DIR}/docker/docker-compose.yml")

## Optional service flags, read through the schema so the default (1) is authoritative
ROLL_SERVICE_PORTAINER="$(getConfig ROLL_SERVICE_PORTAINER 1)"
if [[ "${ROLL_SERVICE_PORTAINER}" == 1 ]]; then
    DOCKER_COMPOSE_ARGS+=("-f")
    DOCKER_COMPOSE_ARGS+=("${ROLL_DIR}/docker/portainer-service.yml")
fi

ROLL_SERVICE_STARTPAGE="$(getConfig ROLL_SERVICE_STARTPAGE 1)"
if [[ "${ROLL_SERVICE_STARTPAGE}" == 1 ]]; then
    DOCKER_COMPOSE_ARGS+=("-f")
    DOCKER_COMPOSE_ARGS+=("${ROLL_DIR}/docker/startpage-service.yml")
fi

## special handling when 'svc up' is run
if [[ "${ROLL_PARAMS[0]}" == "up" ]]; then
    ## update images if needed
    if [[ $(isOnline) == true ]]; then
        "${ROLL_DIR}/bin/roll" svc pull
    fi

    ## sign certificate used by global services
    if [[ ! -f "${ROLL_SSL_DIR}/certs/${ROLL_SERVICE_DOMAIN}.crt.pem" ]]; then
        "${ROLL_DIR}/bin/roll" sign-certificate "${ROLL_SERVICE_DOMAIN}"
    fi

    ## copy configuration files into location where they'll be mounted into containers from
    mkdir -p "${ROLL_HOME_DIR}/etc/traefik"
    sed "s/\${ROLL_SERVICE_DOMAIN}/${ROLL_SERVICE_DOMAIN}/g" "${ROLL_DIR}/config/traefik/traefik.yml" \
        > "${ROLL_HOME_DIR}/etc/traefik/traefik.yml"
    writeTraefikDynamicConfig "${ROLL_HOME_DIR}/etc/traefik/dynamic.yml"

    ## always execute svc up using --detach mode
    if ! (containsElement "-d" "$@" || containsElement "--detach" "$@"); then
        ROLL_PARAMS=("${ROLL_PARAMS[@]:1}")
        ROLL_PARAMS=(up -d "${ROLL_PARAMS[@]}")
    fi
fi

## put the images this pull may supersede on record while they still carry their name; the
## containerd image store keeps no name on a superseded image (see utils/images.sh)
if [[ "${ROLL_PARAMS[0]}" == "pull" || "${ROLL_PARAMS[0]}" == "up" ]]; then
    recordRollImageIds
fi

ROLL_VERSION="$(cat "${ROLL_DIR}/version")"

## pass orchestration through to docker-compose
ROLL_VERSION=${ROLL_VERSION:-"in-dev"} docker compose \
    --project-directory "${ROLL_HOME_DIR}" -p roll \
    "${DOCKER_COMPOSE_ARGS[@]}" "${ROLL_PARAMS[@]}" "$@"

## remove the images this pull (or the up after it) left superseded; see utils/images.sh
if [[ "${ROLL_PARAMS[0]}" == "pull" || "${ROLL_PARAMS[0]}" == "up" ]]; then
    autoCleanupRollImages
fi

## connect peered service containers to environment networks when 'svc up' is run
if [[ "${ROLL_PARAMS[0]}" == "up" ]]; then
    docker network ls -f label=dev.roll.environment.name --format '{{.Name}}' | while IFS= read -r network; do
        connectPeeredServices "${network}"
    done
fi
