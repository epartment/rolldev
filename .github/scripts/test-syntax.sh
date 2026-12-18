#!/usr/bin/env bash
## Parse every command, help and util file with the running bash, and check that no command
## re-invokes its own help.
##
## Run this under the system bash on macOS (bash 3.2): the parse check only means something there,
## because ShellCheck and bash 5 both accept constructs bash 3.2 rejects (an apostrophe inside a
## heredoc nested in $( ), for one). The help check applies to commands on ROLL_CMD_ANYARGS, which
## receive --help themselves; a `roll <name> --help` inside such a command recurses forever.
set -eu

ROLL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${ROLL_DIR}"

failed=0

echo "bash ${BASH_VERSION} syntax check"
for file in bin/roll commands/*.cmd commands/*/*.cmd commands/*.help commands/*/*.help utils/*.sh; do
    [[ -e "${file}" ]] || continue
    if ! errors="$(bash -n "${file}" 2>&1)"; then
        echo "  FAIL  ${file}"
        echo "${errors}" | sed 's/^/        /'
        failed=$((failed + 1))
    fi
done

echo "self-referential --help check"
anyargs=" $(sed -n 's/.*ROLL_CMD_ANYARGS=(\(.*\)).*/\1/p' bin/roll) "
for file in commands/*.cmd commands/*/*.cmd; do
    [[ -e "${file}" ]] || continue
    name="${file##*/}"
    name="${name%.cmd}"
    ## Only commands on ROLL_CMD_ANYARGS receive --help themselves; for everything else bin/roll
    ## renders the help and the inner call terminates, so it is not a defect there.
    case "${anyargs}" in
        *" ${name} "*) ;;
        *) continue ;;
    esac
    if grep -qE "^[[:space:]]*roll[[:space:]]+${name}[[:space:]]+(--help|-h)" "${file}"; then
        echo "  FAIL  ${file} re-invokes 'roll ${name} --help', which recurses forever"
        echo "        source \"\${ROLL_DIR}/commands/usage.cmd\" instead"
        failed=$((failed + 1))
    fi
done

if [[ ${failed} -ne 0 ]]; then
    echo "${failed} file(s) failed."
    exit 1
fi

echo "All files parse and no command re-invokes its own help."
