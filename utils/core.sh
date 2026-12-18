#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## global service containers to be connected with the project docker network
DOCKER_PEERED_SERVICES=("traefik" "tunnel" "mailhog")

## The SSH tunnel container of the shared services (docker/docker-compose.yml), through which host
## tools such as TablePlus and a VNC client reach an environment's containers
ROLL_TUNNEL_HOST="tunnel.roll.test"
ROLL_TUNNEL_PORT=2222

## messaging functions
function success() {
  >&2 printf "\033[32mSUCCESS\033[0m: %s\n" "$*"
}

function info() {
  >&2 printf "\033[33mINFO\033[0m: %s\n" "$*"
}

function warning() {
  >&2 printf "\033[33mWARNING\033[0m: %s\n" "$*"
}

## Advice about how the host or the project is SET UP - an unpinned service version, a
## configuration key roll does not know, a missing or outdated gum. Distinct from warning(), which
## reports something that happened during this run and is never silenced.
##
## Rendered identically, because to a developer it is a warning and nothing changes for them. The
## difference is that an unattended caller can turn it off with ROLL_ADVISORIES=0: a build server
## cannot act on this advice and should not be the one fixing it, while the developer working on
## the same project still has to see it. Suppressing warning() instead would also lose the things
## a build report exists to capture, such as a database volume written by a different engine.
##
## Read from the environment rather than the config schema: ROLL_ADVISORIES is registered there as
## `boolean:optional` precisely so setConfigDefault() never exports a default over the value a
## caller passed in. It is deliberately not settable per project - a committed .env.roll must not
## be able to hide this advice from everyone else working on that project.
function advisory() {
  if [[ "${ROLL_ADVISORIES:-1}" == "0" ]]; then
    return 0
  fi

  >&2 printf "\033[33mWARNING\033[0m: %s\n" "$*"
  return 0
}

## An unprefixed line belonging to an advisory - a blank separator, or one of the values an
## advisory lists. Suppressed by the same switch, so a multi-line advisory disappears whole rather
## than leaving its body behind without the WARNING lines that explained it.
function advisoryLine() {
  if [[ "${ROLL_ADVISORIES:-1}" == "0" ]]; then
    return 0
  fi

  >&2 printf "%s\n" "$*"
  return 0
}

function error() {
  >&2 printf "\033[31mERROR\033[0m: %s\n" "$*"
}

function fatal() {
  error "$@"
  exit 1
}

## draw a box around the given lines, with the text rendered in the given tput setaf color
function box() {
  local color="$1"; shift
  ## b and w must be initialised, not merely declared: bash 4.4 and later apply `set -u` inside
  ## arithmetic contexts, so the `((w < ${#l}))` below aborts on an unset w. bash 3.2 treats it as
  ## 0, which is why this only ever failed on Linux.
  local s=("$@") b="" w=0 use_tput=0 l=""

  ## only enable colors if we have a tty and TERM is set (and not "dumb")
  if [[ -t 1 && -n "${TERM:-}" && "${TERM:-}" != "dumb" ]] && command -v tput >/dev/null 2>&1; then
    use_tput=1
  fi

  for l in "${s[@]}"; do
    ((w < ${#l})) && { b="$l"; w="${#l}"; }
  done

  ((use_tput)) && tput setaf 3
  echo " -${b//?/-}-
| ${b//?/ } |"

  for l in "${s[@]}"; do
    if ((use_tput)); then
      printf '| %s%*s%s |\n' "$(tput setaf "$color")" "-$w" "$l" "$(tput setaf 3)"
    else
      printf '| %*s |\n' "-$w" "$l"
    fi
  done

  echo "| ${b//?/ } |
 -${b//?/-}-"
  ((use_tput)) && tput sgr 0

  return 0
}

## tput setaf colours the box helpers render their text in
ROLL_BOX_COLOR_ERROR=1
ROLL_BOX_COLOR_SUCCESS=2
ROLL_BOX_COLOR_INFO=7

function boxinfo() {
  box "${ROLL_BOX_COLOR_INFO}" "$@"
}

function boxsuccess() {
  box "${ROLL_BOX_COLOR_SUCCESS}" "$@"
}

function boxerror() {
  box "${ROLL_BOX_COLOR_ERROR}" "$@"
}

## print a dotted version (up to four numeric parts) as one comparable integer
function version() {
  echo "$@" | awk -F. '{ printf("%d%03d%03d%03d\n", $1,$2,$3,$4); }'
}

## versionAtLeast <installed> <required>
## True when the installed dotted version is at least the required one. The integers are compared in
## base 10: a 0.x version prints with a leading zero, which `[[ -ge ]]` would read as octal.
function versionAtLeast() {
  local installed required
  installed="$(version "$1")"
  required="$(version "$2")"
  (( 10#${installed} >= 10#${required} ))
}

## capitalize the first letter of a string; bash 3.2 compatible
function capitalize() {
  local s="$1"
  printf '%s%s' "$(printf '%s' "${s:0:1}" | tr '[:lower:]' '[:upper:]')" "${s:1}"
}

## determines if value is present in an array; returns 0 if element is present
## in array, otherwise returns 1
##
## usage: containsElement <needle> <haystack>
##
function containsElement() {
  local e match="$1"
  shift
  for e; do [[ "$e" == "$match" ]] && return 0; done
  return 1
}

## Minimum docker compose version the compose fragments need
ROLL_DOCKER_COMPOSE_REQUIRE="2.2.3"

## The Docker checks run once per process tree. A check that passed exports its marker, and the
## nested roll calls many commands make inherit it and skip the check:
##   ROLL_DOCKER_COMPOSE_VERIFIED=1  the docker CLI exists and docker compose is new enough
##   ROLL_DOCKER_RUNNING_VERIFIED=1  the daemon answered `docker system info`
## Call the assert functions wherever a command needs Docker; after the first pass they cost nothing.

## verify docker is installed and docker compose meets the version constraint
function assertDockerCompose() {
  local installed=""

  if [[ "${ROLL_DOCKER_COMPOSE_VERIFIED:-}" == "1" ]]; then
    return 0
  fi

  if ! command -v docker >/dev/null 2>&1; then
    fatal "docker could not be found; please install and try again."
  fi

  installed="$(docker compose version | grep -oE '[0-9\.]+' | head -n1)"
  if ! versionAtLeast "${installed}" "${ROLL_DOCKER_COMPOSE_REQUIRE}"; then
    fatal "docker compose version should be ${ROLL_DOCKER_COMPOSE_REQUIRE} or higher (${installed} installed)"
  fi

  export ROLL_DOCKER_COMPOSE_VERIFIED=1
}

## verify docker is running
function assertDockerRunning() {
  if [[ "${ROLL_DOCKER_RUNNING_VERIFIED:-}" == "1" ]]; then
    return 0
  fi

  if ! docker system info >/dev/null 2>&1; then
    fatal "Docker does not appear to be running. Please start Docker."
  fi

  export ROLL_DOCKER_RUNNING_VERIFIED=1
}

## methods to peer global services requiring network connectivity with project networks
function connectPeeredServices() {
  local svc
  for svc in "${DOCKER_PEERED_SERVICES[@]}"; do
    info "Connecting ${svc} to $1 network"
    (docker network connect "$1" "${svc}" 2>&1| grep -v 'already exists in network') || true
  done
}

function disconnectPeeredServices() {
  local svc
  for svc in "${DOCKER_PEERED_SERVICES[@]}"; do
    info "Disconnecting ${svc} from $1 network"
    (docker network disconnect "$1" "${svc}" 2>&1| grep -v 'is not connected') || true
  done
}

## Prints "true" when the registry roll's images come from (ROLL_IMAGE_REPOSITORY) answers within
## three seconds, otherwise "false". Any HTTP response counts, a 401 included, so curl runs without
## -f. Answers on stdout rather than by exit status because command packs test `$(isOnline) == true`.
function isOnline() {
  if curl -s -m 3 -o /dev/null "https://$(imageRegistryHost)/v2/" 2>/dev/null; then
    echo "true"
  else
    echo "false"
  fi
}

## escape a raw string for embedding as a JSON string value; the caller supplies the
## surrounding quotes. bash 3.2 safe (pattern substitution only, no external tools).
## usage: printf '"%s"' "$(jsonEscape "$rawValue")"
function jsonEscape() {
  local raw="$1"
  raw="${raw//\\/\\\\}"
  raw="${raw//\"/\\\"}"
  raw="${raw//$'\n'/\\n}"
  raw="${raw//$'\r'/\\r}"
  raw="${raw//$'\t'/\\t}"
  printf '%s' "$raw"
}

## cross-platform sed in-place editing function
## works on both macOS (BSD sed) and Linux (GNU sed)
function sed_inplace() {
    local pattern="$1"
    local file="$2"
    local backup_ext="${3:-.bak}"

    if [[ "$OSTYPE" == "darwin"* ]]; then
        ## macOS (BSD sed) - requires backup extension
        sed -i "$backup_ext" "$pattern" "$file"
    else
        ## Linux (GNU sed) - backup extension is optional
        sed -i"$backup_ext" "$pattern" "$file"
    fi

    ## Remove backup file if it exists and we used .bak extension
    if [[ "$backup_ext" == ".bak" && -f "${file}${backup_ext}" ]]; then
        rm -f "${file}${backup_ext}"
    fi
}
## Hand a database URI to TablePlus without putting it in the process list.
##
## The URI carries the database password, and `open "$uri" -a TablePlus` makes it an argument, so
## anything able to read `ps` can see it for as long as the call lasts - that is finding H2 against
## the internal command pack, where the URI holds real staging and production credentials.
##
## osascript reads its script from stdin, so only "osascript -" appears in the process list.
## `open location` routes by URL scheme, which is what TablePlus registers itself for.
function openInTablePlus() {
  local uri="$1"
  local escaped

  ## AppleScript string literals take the same escapes as C: backslash first, then quote
  escaped="${uri//\\/\\\\}"
  escaped="${escaped//\"/\\\"}"

  if printf 'open location "%s"\n' "${escaped}" | osascript - >/dev/null 2>&1; then
    return 0
  fi

  ## Falling back to `open` puts the password in argv, so say so rather than exposing it silently.
  warning "Could not hand the connection to TablePlus via osascript; falling back to \`open\`,"
  warning "which briefly exposes the database password in the process list."
  open "${uri}" -a "${TABLEPLUS_APP:-TablePlus}"
}
