#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

## allow return codes from sub-process to bubble up normally
trap '' ERR

if [ -z "${ROLL_PARAMS[*]}" ]; then
	"${ROLL_DIR}/bin/roll" add-php-ext --help
	exit 0
fi

ROLL_ENV_SHELL_CONTAINER=${ROLL_ENV_SHELL_CONTAINER:-php-fpm}
ROLL_ENV_SHELL_DEBUG_CONTAINER=${ROLL_ENV_SHELL_DEBUG_CONTAINER:-php-debug}

ADD_PHP_EXT_FAILED=0
for ADD_PHP_EXT_SERVICE in "${ROLL_ENV_SHELL_CONTAINER}" "${ROLL_ENV_SHELL_DEBUG_CONTAINER}"; do
	if ! "${ROLL_DIR}/bin/roll" env exec -u root -T "${ADD_PHP_EXT_SERVICE}" \
		install-php-extensions "${ROLL_PARAMS[@]}"
	then
		error "Installing PHP extension(s) ${ROLL_PARAMS[*]} in ${ADD_PHP_EXT_SERVICE} failed"
		ADD_PHP_EXT_FAILED=1
		continue
	fi

	## php-fpm reads conf.d only when its master process starts, so the CLI sees the new extension at
	## once while the FPM workers serving the site keep running without it. USR2 makes the master
	## (PID 1) reload its configuration and respawn the workers gracefully; recreating the container
	## instead would discard the extension, which lives only in the container layer.
	if ! "${ROLL_DIR}/bin/roll" env exec -u root -T "${ADD_PHP_EXT_SERVICE}" \
		sh -c 'grep -q php-fpm /proc/1/cmdline && kill -USR2 1'
	then
		warning "Could not reload php-fpm in ${ADD_PHP_EXT_SERVICE};" \
			"the site will not load ${ROLL_PARAMS[*]} until php-fpm restarts"
		ADD_PHP_EXT_FAILED=1
	fi
done

if [[ "${ADD_PHP_EXT_FAILED}" == "1" ]]; then
	exit 1
fi

success "PHP extension(s) ${ROLL_PARAMS[*]} installed and php-fpm reloaded in" \
	"${ROLL_ENV_SHELL_CONTAINER} and ${ROLL_ENV_SHELL_DEBUG_CONTAINER}"
