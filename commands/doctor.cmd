#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## `doctor` is on roll's ROLL_CMD_ANYARGS list (needed so --format and --ignore-services reach this
## script - also true when reached via `roll env doctor`, since `env` is already anyargs), so
## roll's own parser stops at the first dash-prefixed argument and leaves it in "$@". Parse flags
## from "$@", not ROLL_PARAMS.
DOCTOR_FORMAT="human"
DOCTOR_IGNORE_SERVICES=""
doctorArgs=("$@")
i=0
while [[ $i -lt ${#doctorArgs[@]} ]]; do
    case "${doctorArgs[$i]}" in
        -h|--help)
            ## Do NOT re-invoke `roll doctor --help` here - doctor is on ROLL_CMD_ANYARGS, so
            ## re-invoking roll lands right back on this branch and forks until killed.
            source "${ROLL_DIR}/commands/usage.cmd"
            ;;
        --format=*)
            DOCTOR_FORMAT="${doctorArgs[$i]#*=}"
            ;;
        --format)
            i=$((i + 1))
            DOCTOR_FORMAT="${doctorArgs[$i]:-}"
            ;;
        --ignore-services=*)
            ## Appended rather than assigned, so repeating the flag adds to the list instead of
            ## replacing it - a caller composing the list from several sources needs that.
            DOCTOR_IGNORE_SERVICES="${DOCTOR_IGNORE_SERVICES},${doctorArgs[$i]#*=}"
            ;;
        --ignore-services)
            i=$((i + 1))
            DOCTOR_IGNORE_SERVICES="${DOCTOR_IGNORE_SERVICES},${doctorArgs[$i]:-}"
            ;;
        *)
            fatal "Unsupported argument ${doctorArgs[$i]}"
            ;;
    esac
    i=$((i + 1))
done

if [[ "${DOCTOR_FORMAT}" != "human" && "${DOCTOR_FORMAT}" != "json" ]]; then
    fatal "Unsupported --format value '${DOCTOR_FORMAT}' (expected: human, json)"
fi

## Whitespace is stripped so "--ignore-services=nginx, elasticsearch" behaves like the unspaced
## form. The leading and duplicate commas the append above can leave are not normalised away,
## because the membership test below anchors on a comma either side of the needle and does not
## care - with the one exception it guards explicitly: an EMPTY needle.
DOCTOR_IGNORE_SERVICES="${DOCTOR_IGNORE_SERVICES// /}"

## doctorServiceIgnored <service-name>
## True when the caller asked for this service's checks to be skipped. Matches the compose/roll
## service name, so one name covers every check belonging to it (a container's health, a search
## engine's cluster health AND its write probe). A name that matches nothing in this environment
## is not an error: one fixed invocation has to work across projects that run different services.
function doctorServiceIgnored() {
    local needle="$1"
    ## An empty needle must never match. The list can legitimately contain an empty element - a
    ## trailing comma, or the leading one the append above leaves - and the comma-anchored test
    ## below would otherwise report every unnamed check as deliberately ignored.
    [[ -z "${needle}" ]] && return 1
    [[ -z "${DOCTOR_IGNORE_SERVICES}" ]] && return 1
    case ",${DOCTOR_IGNORE_SERVICES}," in
        *",${needle},"*) return 0 ;;
    esac
    return 1
}

## Per-check results, in the order the checks run. Rendered as a table/box for human output or a
## {check, ok, detail} array for --format json.
CHECK_NAMES=()
CHECK_OK=()
CHECK_DETAILS=()

## recordCheck <name> <0|1|skip> <detail>
## `skip` is a third state, not a pass: a skipped check never sets DOCTOR_ANY_FAILED, but it is
## still listed, so the report says what was not checked instead of quietly shrinking.
function recordCheck() {
    CHECK_NAMES+=("$1")
    CHECK_OK+=("$2")
    CHECK_DETAILS+=("$3")
    return 0
}

## recordIgnoredCheck <name> <service>
function recordIgnoredCheck() {
    recordCheck "$1" "skip" "Skipped: $2 is in --ignore-services."
    return 0
}

## Renders every recorded check and sets DOCTOR_ANY_FAILED (0/1) as a global rather than relying on
## a function return status - bin/roll sources this file under `set -e`, and a plain function call
## returning non-zero at the top level would kill the whole command before the caller could act on
## the result.
DOCTOR_ANY_FAILED=0
function renderDoctorReport() {
    DOCTOR_ANY_FAILED=0
    local idx=0
    while [[ $idx -lt ${#CHECK_OK[@]} ]]; do
        [[ "${CHECK_OK[$idx]}" == "0" ]] && DOCTOR_ANY_FAILED=1
        idx=$((idx + 1))
    done

    if [[ "${DOCTOR_FORMAT}" == "json" ]]; then
        local out="{\"checks\":["
        idx=0
        while [[ $idx -lt ${#CHECK_NAMES[@]} ]]; do
            [[ $idx -gt 0 ]] && out+=","
            ## A skipped check reports "ok": null rather than true - a consumer must be able to
            ## tell "this passed" from "this was not looked at". Existing consumers testing for
            ## `false` are unaffected, and nothing emits null unless --ignore-services is used.
            local okWord="false"
            [[ "${CHECK_OK[$idx]}" == "1" ]] && okWord="true"
            [[ "${CHECK_OK[$idx]}" == "skip" ]] && okWord="null"
            out+="{\"check\":\"$(jsonEscape "${CHECK_NAMES[$idx]}")\","
            out+="\"ok\":${okWord},"
            out+="\"detail\":\"$(jsonEscape "${CHECK_DETAILS[$idx]}")\"}"
            idx=$((idx + 1))
        done
        out+="],\"ok\":$([[ ${DOCTOR_ANY_FAILED} -eq 0 ]] && echo true || echo false)}"
        printf '%s\n' "${out}"
    else
        ## Plain text, deliberately with no ANSI in the lines themselves - styledBox's non-TTY
        ## fallback (utils/core.sh box()) measures column width from raw character count, so an
        ## embedded escape sequence would misalign the border.
        local lines=()
        idx=0
        while [[ $idx -lt ${#CHECK_NAMES[@]} ]]; do
            local mark="FAIL"
            [[ "${CHECK_OK[$idx]}" == "1" ]] && mark="OK  "
            [[ "${CHECK_OK[$idx]}" == "skip" ]] && mark="SKIP"
            lines+=("$(printf '%s  %-24s %s' "${mark}" "${CHECK_NAMES[$idx]}" "${CHECK_DETAILS[$idx]}")")
            idx=$((idx + 1))
        done

        ## The footer names the skips rather than claiming a clean bill of health: "All checks
        ## passed" after --ignore-services silenced a failing service would be the one line a
        ## reader takes at face value.
        local skipped=0
        idx=0
        while [[ $idx -lt ${#CHECK_OK[@]} ]]; do
            [[ "${CHECK_OK[$idx]}" == "skip" ]] && skipped=$((skipped + 1))
            idx=$((idx + 1))
        done

        local skipNote=""
        [[ ${skipped} -gt 0 ]] && skipNote=" (${skipped} skipped via --ignore-services)"

        if [[ ${DOCTOR_ANY_FAILED} -eq 0 ]]; then
            styledBox 2 "roll env doctor: ${ROLL_ENV_NAME:-environment}" "" "${lines[@]}" "" "All checks passed${skipNote}."
        else
            styledBox 1 "roll env doctor: ${ROLL_ENV_NAME:-environment}" "" "${lines[@]}" "" "One or more checks failed${skipNote}."
        fi
    fi

    return 0
}

## Loads .env.roll without the usual `|| exit $?` pattern most project-scoped commands use - a
## doctor tool that dies on a bare stderr line instead of naming the failure in its own report
## defeats the point of having a report.
doctorEnvPathStatus=0
ROLL_ENV_PATH="$(locateEnvPath 2>/dev/null)" || doctorEnvPathStatus=$?

if [[ ${doctorEnvPathStatus} -ne 0 || -z "${ROLL_ENV_PATH}" ]]; then
    recordCheck "env-config" 0 "No .env.roll found in this directory or its parents. Run 'roll env-init' first."
    renderDoctorReport
    exit "${DOCTOR_ANY_FAILED}"
fi

doctorLoadConfigStatus=0
loadEnvConfig "${ROLL_ENV_PATH}" || doctorLoadConfigStatus=$?

if [[ ${doctorLoadConfigStatus} -ne 0 ]]; then
    recordCheck "env-config" 0 "Failed to load ${ROLL_ENV_PATH}/.env.roll."
    renderDoctorReport
    exit "${DOCTOR_ANY_FAILED}"
fi

recordCheck "env-config" 1 "Environment '${ROLL_ENV_NAME}' (${ROLL_ENV_TYPE}) loaded from ${ROLL_ENV_PATH}/.env.roll."

if docker system info >/dev/null 2>&1; then
    recordCheck "docker" 1 "Docker daemon is reachable."
else
    recordCheck "docker" 0 "Docker daemon is not reachable. Start Docker and try again."
fi

## Containers healthy - reuses the healthchecks added to environments/includes/*.base.yml rather
## than re-implementing probes. One docker ps call for every container this project has (mirrors
## the single-call pattern in describe.cmd - a per-service lookup measured 9.8s against 1.3s and
## was reverted there), then one batched docker inspect for health status instead of one call per
## container.
function checkContainerHealth() {
    local containerIds=() containerNames=() containerServices=() containerStates=()
    local line cId cName cService cState
    while IFS='|' read -r cId cName cService cState; do
        [[ -z "${cId}" ]] && continue
        containerIds+=("${cId}")
        containerNames+=("${cName}")
        containerServices+=("${cService}")
        containerStates+=("${cState}")
    done < <(docker ps -a \
        --filter "label=com.docker.compose.project=${ROLL_ENV_NAME}" \
        --format '{{.ID}}|{{.Names}}|{{.Label "com.docker.compose.service"}}|{{.State}}' 2>/dev/null)

    if [[ ${#containerIds[@]} -eq 0 ]]; then
        recordCheck "containers" 0 "No containers found for '${ROLL_ENV_NAME}'. Is the environment running ('roll env up')?"
        return 0
    fi

    ## Parsed into parallel arrays with pure bash string handling (no per-container grep/cut fork)
    ## rather than re-filtering the raw docker inspect output inside the lookup loop below.
    local healthNames=() healthStatuses=()
    local healthLine healthName healthStatus
    while IFS='~' read -r healthName healthStatus; do
        [[ -z "${healthName}" ]] && continue
        healthNames+=("${healthName#/}")
        healthStatuses+=("${healthStatus}")
    done < <(docker inspect \
        --format '{{.Name}}~{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' \
        "${containerIds[@]}" 2>/dev/null)

    local idx=0 health=""
    while [[ $idx -lt ${#containerIds[@]} ]]; do
        health=""
        local hIdx=0
        while [[ $hIdx -lt ${#healthNames[@]} ]]; do
            if [[ "${healthNames[$hIdx]}" == "${containerNames[$idx]}" ]]; then
                health="${healthStatuses[$hIdx]}"
                break
            fi
            hIdx=$((hIdx + 1))
        done

        if doctorServiceIgnored "${containerServices[$idx]}"; then
            recordIgnoredCheck "container:${containerServices[$idx]}" "${containerServices[$idx]}"
        elif [[ "${containerStates[$idx]}" != "running" ]]; then
            recordCheck "container:${containerServices[$idx]}" 0 "${containerNames[$idx]} is ${containerStates[$idx]}, not running."
        elif [[ "${health}" == "healthy" ]]; then
            recordCheck "container:${containerServices[$idx]}" 1 "${containerNames[$idx]} is running and healthy."
        elif [[ "${health}" == "none" || -z "${health}" ]]; then
            recordCheck "container:${containerServices[$idx]}" 1 "${containerNames[$idx]} is running (no healthcheck configured)."
        elif [[ "${health}" == "starting" ]]; then
            recordCheck "container:${containerServices[$idx]}" 0 "${containerNames[$idx]} is running but its healthcheck is still starting."
        else
            recordCheck "container:${containerServices[$idx]}" 0 "${containerNames[$idx]} is running but reports health '${health}'."
        fi
        idx=$((idx + 1))
    done
    return 0
}
checkContainerHealth

## runningState <docker ps filter>...
## Prints the state of the container matching the filters (running, exited, ...), or nothing when
## there is none or Docker does not answer - the docker check above already reports that.
function runningState() {
    local filters=() filter=""

    for filter in "$@"; do
        filters+=(--filter "${filter}")
    done
    docker ps "${filters[@]}" --format '{{.State}}' 2>/dev/null | head -n1

    return 0
}

## Required host ports free. Per-project containers never publish ports directly (they route
## through the shared traefik container on the roll network - see describe.cmd's PROJECT_URL and
## environments/includes/*.base.yml's traefik labels), so what every project actually depends on
## is the fixed set of ports the global roll stack publishes (docker/docker-compose.yml): traefik
## on 80/443 and dnsmasq on 53/udp. If the owning container is running, docker already proved the
## port is bound correctly (it refuses to start otherwise); only when it is not running do we probe
## the port directly to tell "free" (not started yet) apart from "occupied by something else".
function checkGlobalPort() {
    local port="$1" proto="$2" containerName="$3" label="$4"

    if doctorServiceIgnored "${containerName}"; then
        recordIgnoredCheck "port-${port}" "${containerName}"
        return 0
    fi

    local state=""
    state="$(runningState "name=^${containerName}$")"

    if [[ "${state}" == "running" ]]; then
        recordCheck "port-${port}" 1 "${label} (${port}/${proto}) is bound by the running ${containerName} container."
        return 0
    fi

    local occupied=0
    if command -v lsof >/dev/null 2>&1; then
        if [[ "${proto}" == "udp" ]]; then
            if lsof -nP -iUDP:"${port}" >/dev/null 2>&1; then
                occupied=1
            fi
        elif lsof -nP -iTCP:"${port}" -sTCP:LISTEN >/dev/null 2>&1; then
            occupied=1
        fi
    fi

    if [[ ${occupied} -eq 1 ]]; then
        recordCheck "port-${port}" 0 "${label} (${port}/${proto}) is occupied by another process and ${containerName} is not running."
    else
        recordCheck "port-${port}" 1 "${label} (${port}/${proto}) is free (${containerName} is not currently running)."
    fi
    return 0
}
checkGlobalPort 80 tcp traefik "Traefik HTTP"
checkGlobalPort 443 tcp traefik "Traefik HTTPS"
checkGlobalPort 53 udp dnsmasq "dnsmasq DNS"

if [[ "${ROLL_BROWSERSYNC}" == "1" && "${ROLL_PUBLISH_PORTS}" == "1" ]]; then
    ## Nested inside the enablement test, not beside it, so an ignored service name only produces
    ## a SKIP line for a check this environment would actually have run.
    if doctorServiceIgnored "browsersync"; then
        recordIgnoredCheck "port-browsersync" "browsersync"
    else
        ## the browsersync fragments publish the ports on php-fpm, not on a container of their own
        browsersyncState="$(runningState "label=com.docker.compose.project=${ROLL_ENV_NAME}" \
            "label=com.docker.compose.service=php-fpm")"
        if [[ "${browsersyncState}" == "running" ]]; then
            recordCheck "port-browsersync" 1 "BrowserSync ports are bound by the running php-fpm container."
        else
            recordCheck "port-browsersync" 1 "BrowserSync is enabled but php-fpm is not running yet; ports are assigned at 'roll env up'."
        fi
    fi
fi

## Configured search engine answers /_cluster/health non-red and accepts a throwaway index write.
## A green cluster that cannot be written to (e.g. a disk watermark hit, read-only-allow-delete) is
## exactly the failure a health-only probe would miss. Reached through traefik on the project
## domain, not the container's internal port - matches how every other service in this project is
## already reachable from the host (see describe.cmd's PROJECT_URL / opensearch.base.yml's traefik
## labels), so this needs no `roll env exec`.
function checkSearchEngine() {
    local engine="$1"

    ## Returns before the probes, not after: each curl carries a 5s timeout, so an unreachable
    ## engine the caller already knows about would otherwise cost 10s per engine to reach a
    ## result it asked to have ignored.
    if doctorServiceIgnored "${engine}"; then
        recordIgnoredCheck "search-engine:${engine}" "${engine}"
        return 0
    fi

    local engineLabel=""
    engineLabel="$(capitalize "${engine}")"
    local baseUrl="https://${engine}.${TRAEFIK_DOMAIN}"

    local health="" status=""
    health="$(curl -sk -m 5 "${baseUrl}/_cluster/health" 2>/dev/null)" || true
    status="$(printf '%s' "${health}" | grep -o '"status":"[a-z]*"' | cut -d'"' -f4)"

    if [[ -z "${status}" ]]; then
        recordCheck "search-engine:${engine}" 0 "${engineLabel} did not answer at ${baseUrl}/_cluster/health."
        return 0
    fi

    if [[ "${status}" == "red" ]]; then
        recordCheck "search-engine:${engine}" 0 "${engineLabel} cluster health is red at ${baseUrl}."
        return 0
    fi

    recordCheck "search-engine:${engine}" 1 "${engineLabel} cluster health is ${status} at ${baseUrl}."

    ## The index name carries this invocation's PID so a leftover from an interrupted run cannot
    ## make the PUT fail as resource_already_exists, and so the cleanup below only ever removes an
    ## index this invocation created - the DELETE is skipped entirely when the PUT did not succeed.
    local probeIndex="roll-doctor-probe-$$"
    local writeCode=""
    writeCode="$(curl -sk -m 5 -o /dev/null -w '%{http_code}' -X PUT "${baseUrl}/${probeIndex}" \
        -H 'Content-Type: application/json' -d '{}' 2>/dev/null)" || true

    if [[ "${writeCode}" == "200" || "${writeCode}" == "201" ]]; then
        curl -sk -m 5 -o /dev/null -X DELETE "${baseUrl}/${probeIndex}" 2>/dev/null || true
        recordCheck "search-engine-write:${engine}" 1 "${engineLabel} accepted a throwaway index write at ${baseUrl}/${probeIndex}."
    else
        recordCheck "search-engine-write:${engine}" 0 "${engineLabel} rejected a throwaway index write at ${baseUrl}/${probeIndex} (HTTP ${writeCode:-no response})."
    fi
    return 0
}

if [[ "${ROLL_OPENSEARCH}" == "1" ]]; then
    checkSearchEngine "opensearch"
fi
if [[ "${ROLL_ELASTICSEARCH}" == "1" ]]; then
    checkSearchEngine "elasticsearch"
fi
if [[ "${ROLL_OPENSEARCH}" != "1" && "${ROLL_ELASTICSEARCH}" != "1" ]]; then
    recordCheck "search-engine" 1 "No search engine enabled for this environment."
fi

## Disk headroom on the Docker data root. DockerRootDir lives inside a VM on Docker Desktop /
## OrbStack, so it is not reachable from the host filesystem there; probe from inside an
## already-running project container instead, which sees the real backing storage regardless of
## host OS. Only falls back to spinning up a new container when nothing from this project is
## running to probe from.
function checkDiskHeadroom() {
    local dockerRoot="" dfLine=""
    dockerRoot="$(docker system info --format '{{.DockerRootDir}}' 2>/dev/null)" || true

    if [[ -n "${dockerRoot}" && -d "${dockerRoot}" ]]; then
        dfLine="$(df -Pk "${dockerRoot}" 2>/dev/null | tail -n1)"
    fi

    if [[ -z "${dfLine}" ]]; then
        local probeContainer=""
        probeContainer="$(docker ps \
            --filter "label=com.docker.compose.project=${ROLL_ENV_NAME}" \
            --filter "status=running" \
            --format '{{.Names}}' 2>/dev/null | head -n1)"
        if [[ -n "${probeContainer}" ]]; then
            dfLine="$(docker exec "${probeContainer}" df -Pk / 2>/dev/null | tail -n1)"
        fi
    fi

    if [[ -z "${dfLine}" ]]; then
        recordCheck "disk" 0 "Could not determine Docker data root disk usage (no running container to probe and the Docker data root is not reachable from the host)."
        return 0
    fi

    local availKb="" usePercent="" availGb="" minGb=5
    availKb="$(echo "${dfLine}" | awk '{print $4}')"
    usePercent="$(echo "${dfLine}" | awk '{print $5}')"
    availGb=$(( ${availKb:-0} / 1024 / 1024 ))

    if [[ ${availGb} -lt ${minGb} ]]; then
        recordCheck "disk" 0 "Only ${availGb}GB free on the Docker data root (${usePercent} used) - below the ${minGb}GB minimum."
    else
        recordCheck "disk" 1 "${availGb}GB free on the Docker data root (${usePercent} used)."
    fi
    return 0
}
checkDiskHeadroom

renderDoctorReport
exit "${DOCTOR_ANY_FAILED}"
