#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
source "${ROLL_DIR}/utils/container.sh"

if [[ ${ROLL_SELENIUM} -ne 1 ]] || [[ ${ROLL_SELENIUM_DEBUG} -ne 1 ]]; then
  fatal "The project environment must have ROLL_SELENIUM and ROLL_SELENIUM_DEBUG enabled to use this command"
fi

## the VNC server of the selenium debug image: its port and its fixed default password
SELENIUM_VNC_PORT=5900
SELENIUM_VNC_PASSWORD="secret"

ROLL_SELENIUM_INDEX="${ROLL_PARAMS[0]:-1}"
ROLL_SELENIUM_SERVICE="${ROLL_PARAMS[1]:-selenium}"

if [[ ! "${ROLL_SELENIUM_INDEX}" =~ ^[1-9][0-9]*$ ]]; then
  fatal "The container index must be a number from 1 up, got \"${ROLL_SELENIUM_INDEX}\"."
fi

## resolve the container through its Compose labels instead of reconstructing its name, since the
## separator/format differs between Compose versions
findServiceContainer "${ROLL_SELENIUM_SERVICE}" "${ROLL_SELENIUM_INDEX}"
if [[ -z "${SERVICE_CONTAINER_ID}" ]]; then
  fatal "No running container found for the \"${ROLL_SELENIUM_SERVICE}\" service (index ${ROLL_SELENIUM_INDEX})."
fi

ROLL_SELENIUM_VNC=$(docker container inspect --format '{{ .Name }}' "${SERVICE_CONTAINER_ID}" 2>/dev/null) || true
ROLL_SELENIUM_VNC="${ROLL_SELENIUM_VNC#/}"
if [[ -z "${ROLL_SELENIUM_VNC}" ]]; then
  fatal "Could not resolve the container name for the \"${ROLL_SELENIUM_SERVICE}\" service."
fi

if ! command -v remmina >/dev/null 2>&1; then
  EXPOSE_PORT=$((SELENIUM_VNC_PORT + ROLL_SELENIUM_INDEX))

  info "Connect with your VNC client to 127.0.0.1:${EXPOSE_PORT}"
  info "    Password: ${SELENIUM_VNC_PASSWORD}"
  info "You can also use URL: vnc://127.0.0.1:${EXPOSE_PORT}/?VncPassword=${SELENIUM_VNC_PASSWORD}"
  ssh -N -L "localhost:${EXPOSE_PORT}:${ROLL_SELENIUM_VNC}:${SELENIUM_VNC_PORT}" "${ROLL_TUNNEL_HOST}"
else

  cat > "${ROLL_ENV_PATH}/.remmina" <<-EOF
	[remmina]
	name=${ROLL_SELENIUM_VNC} Debug
	proxy=
	ssh_enabled=1
	colordepth=8
	server=${ROLL_SELENIUM_VNC}
	ssh_auth=3
	quality=9
	scale=1
	ssh_username=user
	password=.
	disablepasswordstoring=0
	viewmode=1
	window_width=1200
	window_height=780
	ssh_server=${ROLL_TUNNEL_HOST}:${ROLL_TUNNEL_PORT}
	protocol=VNC
	EOF

  info "Launching VNC session via Remmina. Password is \"${SELENIUM_VNC_PASSWORD}\""
  remmina -c "${ROLL_ENV_PATH}/.remmina"
fi
