#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

source "${ROLL_DIR}/utils/mydumper.sh"
loadMydumperContext

## allow return codes from sub-process to bubble up normally
trap '' ERR

## default output directory (project-relative, dumped as www-data inside php-fpm)
MYDUMPER_OUTPUT_DIR="${MYDUMPER_DEFAULT_DIR}"

## inject connection defaults unless the caller already supplied them
HAS_OUTPUT=0
HAS_DATABASE=0
for arg in "${ROLL_PARAMS[@]}" "$@"; do
    case "$arg" in
        -o|--outputdir|--outputdir=*) HAS_OUTPUT=1 ;;
        -B|--database|--database=*) HAS_DATABASE=1 ;;
    esac
done

## connect as root: a consistent dump needs the RELOAD/BACKUP_ADMIN privilege
## (BACKUP STAGE START / FLUSH TABLES), which the limited app user lacks; the password is passed
## by runMydumperTool, not as an argument
MYDUMPER_ARGS=(--host=db --user=root)
[[ ${HAS_DATABASE} -eq 0 ]] && MYDUMPER_ARGS+=(--database="${MYSQL_DATABASE}")
[[ ${HAS_OUTPUT} -eq 0 ]] && MYDUMPER_ARGS+=(--outputdir="${MYDUMPER_OUTPUT_DIR}")

## ensure the default output directory exists before dumping into it
[[ ${HAS_OUTPUT} -eq 0 ]] && "${ROLL_DIR}/bin/roll" clinotty mkdir -p "${MYDUMPER_OUTPUT_DIR}"

runMydumperTool mydumper "${MYDUMPER_ARGS[@]}" "${ROLL_PARAMS[@]}" "$@"
