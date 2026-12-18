#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Environment-type usage fragments set the variables the global usage.help embeds. bin/roll has
## already read ROLL_ENV_TYPE from the project, so no configuration load is needed here.
if [[ -n "${ROLL_ENV_TYPE:-}" ]]; then
  for usage_fragment in \
    "${ROLL_DIR}/commands/${ROLL_ENV_TYPE}/usage.help" \
    "${ROLL_HOME_DIR}/commands/${ROLL_ENV_TYPE}/usage.help" \
    "${ROLL_HOME_DIR}/reclu/${ROLL_ENV_TYPE}/usage.help"
  do
    if [[ -f "${usage_fragment}" ]]; then
      source "${usage_fragment}"
    fi
  done
fi

## Load usage info for the given command falling back on default usage text
if [[ -f "${ROLL_CMD_HELP}" ]]; then
  source "${ROLL_CMD_HELP}"
elif [[ -f "${ROLL_HOME_DIR}/commands/usage.help" ]]; then
  source "${ROLL_HOME_DIR}/commands/usage.help"
elif [[ -f "${ROLL_HOME_DIR}/reclu/usage.help" ]]; then
  source "${ROLL_HOME_DIR}/reclu/usage.help"
else
  source "${ROLL_DIR}/commands/usage.help"
fi

echo -e "${ROLL_USAGE}"
exit 1
