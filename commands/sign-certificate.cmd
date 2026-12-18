#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

source "${ROLL_DIR}/utils/install.sh"

if (( ${#ROLL_PARAMS[@]} == 0 )); then
  fatal "Command '${ROLL_CMD_VERB}' requires a hostname as an argument, please use --help for details."
fi

if [[ ! -f "${ROLL_CA_CERT}" ]]; then
  fatal "Missing the root CA file. Please run 'roll install' and try again."
fi

CERTIFICATE_NAME="${ROLL_PARAMS[0]}"
CERTIFICATE_SAN_LIST=""
CERTIFICATE_PERMITTED_DOMAINS="$(rollCaPermittedDomains)"
for hostname in "${ROLL_PARAMS[@]}"; do
  CERTIFICATE_SAN_LIST+="${CERTIFICATE_SAN_LIST:+,}DNS:${hostname},DNS:*.${hostname}"
  if ! isNamePermittedByRollCa "${hostname}" "${CERTIFICATE_PERMITTED_DOMAINS}"; then
    warning "The root CA is limited to .test domains and ROLL_SERVICE_DOMAIN, so browsers will reject" \
      "this certificate for ${hostname}."
  fi
done

mkdir -p "${ROLL_SSL_DIR}/certs"

if [[ -f "${ROLL_SSL_DIR}/certs/${CERTIFICATE_NAME}.key.pem" ]]; then
  warning "Certificate for ${CERTIFICATE_NAME} already exists! Overwriting..."
fi

info "Generating private key ${CERTIFICATE_NAME}.key.pem"
generateRollCertificateKey "${CERTIFICATE_NAME}"

info "Generating certificate ${CERTIFICATE_NAME}.crt.pem"
issueRollCertificate "${CERTIFICATE_NAME}" "${CERTIFICATE_SAN_LIST}"

if isRollTraefikRunning; then
  info "Updating traefik"
  "${ROLL_DIR}/bin/roll" svc up traefik
  "${ROLL_DIR}/bin/roll" svc restart traefik
fi
