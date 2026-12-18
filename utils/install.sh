#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## The local root CA and the certificates it signs for traefik.
##
## The CA is trusted system-wide, so it carries a critical nameConstraints extension: it can only issue
## certificates for .test (and a custom ROLL_SERVICE_DOMAIN outside .test), and every IP address is
## excluded. Whoever obtains its key cannot use it to intercept traffic to any other site. Nothing roll
## runs signs for localhost or an IP address, so neither is permitted.
ROLL_CA_DIR="${ROLL_SSL_DIR}/rootca"
ROLL_CA_KEY="${ROLL_CA_DIR}/private/ca.key.pem"
ROLL_CA_CERT="${ROLL_CA_DIR}/certs/ca.cert.pem"
ROLL_CA_COMMON_NAME_PREFIX="RollDev Proxy Local CA"
ROLL_CA_KEY_BITS=2048
ROLL_CA_VALIDITY_DAYS=7300
ROLL_CA_FIRST_SERIAL=1000
ROLL_CERT_KEY_BITS=2048
ROLL_CERT_VALIDITY_DAYS=365
ROLL_CERT_SUBJECT_PREFIX="/C=US/O=getroll.dev"
ROLL_DEFAULT_SERVICE_DOMAIN="roll.test"

## where each supported trust store keeps the CA
ROLL_CA_ANCHOR_FEDORA="/etc/pki/ca-trust/source/anchors/roll-proxy-local-ca.cert.pem"
ROLL_CA_ANCHOR_DEBIAN="/usr/local/share/ca-certificates/roll-proxy-local-ca.crt"
ROLL_CA_KEYCHAIN_DARWIN="/Library/Keychains/System.keychain"

## Present while an existing CA still lacks name constraints because the install that found it had no
## terminal to ask for sudo. assertRollDevInstall re-runs the install on the next interactive call.
ROLL_CA_MIGRATION_PENDING="${ROLL_HOME_DIR}/.ca-migration-pending"

ROLL_TUNNEL_HOST="tunnel.roll.test"
ROLL_TUNNEL_PORT=2222
ROLL_TUNNEL_KEY="${ROLL_HOME_DIR}/tunnel/ssh_key"
ROLL_TUNNEL_KEY_BITS=2048

## Load the global service settings (~/.roll/.env, the file compose also reads for `roll svc`).
function loadGlobalServiceConfig() {
  initConfigSchema
  if [[ -f "${ROLL_HOME_DIR}/.env" ]]; then
    loadConfigFromFile "${ROLL_HOME_DIR}/.env"
  fi
}

## The domain the global services answer on. Validated here because it ends up in the CA's name
## constraints and in traefik's configuration. Call loadGlobalServiceConfig first.
function rollServiceDomain() {
  local domain label='[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?'
  domain="$(getConfig ROLL_SERVICE_DOMAIN "${ROLL_DEFAULT_SERVICE_DOMAIN}")"
  if [[ ! "${domain}" =~ ^${label}(\.${label})*$ ]]; then
    fatal "ROLL_SERVICE_DOMAIN=${domain} is not a valid domain name."
  fi
  echo "${domain}"
}

function rollCaNameConstraints() {
  local domain constraints="critical,permitted;DNS:.test,permitted;DNS:test"
  domain="$(rollServiceDomain)"
  if [[ "${domain}" != "test" && "${domain}" != *.test ]]; then
    constraints+=",permitted;DNS:${domain}"
  fi
  echo "${constraints},excluded;IP:0.0.0.0/0.0.0.0,excluded;IP:0:0:0:0:0:0:0:0/0:0:0:0:0:0:0:0"
}

## The DNS names the root CA may issue for, one per line; nothing when it is unconstrained.
function rollCaPermittedDomains() {
  openssl x509 -noout -text -in "${ROLL_CA_CERT}" | awk '
    /Permitted:/ { permitted = 1; next }
    /Excluded:|X509v3|Signature Algorithm/ { permitted = 0 }
    permitted && /DNS:/ { gsub(/^[ \t]+|[ \t]+$/, ""); sub(/^DNS:/, ""); print }
  '
}

## The DNS names a newly created root CA permits, one per line (the DNS part of rollCaNameConstraints).
function rollCaIntendedDomains() {
  local constraints entry entries
  constraints="$(rollCaNameConstraints)" || return 1
  IFS=',' read -r -a entries <<< "${constraints}"
  for entry in "${entries[@]}"; do
    if [[ "${entry}" == permitted\;DNS:* ]]; then
      echo "${entry#permitted;DNS:}"
    fi
  done
}

## The names in one certificate's SANs (rollCertificateSans format) that a CA with the given permitted
## DNS names may not issue for, space-separated. IP addresses are always outside: the CA excludes them.
## usage: rollSansOutside <sans> <permitted domains>
function rollSansOutside() {
  local sans="$1" permitted="$2" san outside="" sans_list
  IFS=',' read -r -a sans_list <<< "${sans}"
  for san in "${sans_list[@]}"; do
    if [[ "${san}" == IP:* ]]; then
      outside+=" ${san#IP:}"
    elif [[ "${san}" == DNS:* ]] && ! isNamePermittedByRollCa "${san#DNS:}" "${permitted}"; then
      outside+=" ${san#DNS:}"
    fi
  done
  echo "${outside# }"
}

## Every certificate under ~/.roll/ssl/certs with names a newly created CA could not issue for, one
## "<certificate>: <names>" line each.
function rollCertificatesOutsideNewCa() {
  local permitted cert outside
  permitted="$(rollCaIntendedDomains)" || return 1
  for cert in "${ROLL_SSL_DIR}/certs/"*.crt.pem; do
    [[ -f "${cert}" ]] || continue
    outside="$(rollSansOutside "$(rollCertificateSans "${cert}")" "${permitted}")"
    [[ -n "${outside}" ]] && echo "${cert##*/}: ${outside}"
  done
  return 0
}

## Succeeds when a CA with the given permitted DNS names (rollCaPermittedDomains, one per line) may
## issue a certificate for the given name or a wildcard of it. An empty list means unconstrained.
## usage: isNamePermittedByRollCa <name> <permitted domains>
function isNamePermittedByRollCa() {
  local name="${1#\*.}" permitted="$2" domain
  [[ -z "${permitted}" ]] && return 0

  while IFS= read -r domain; do
    if [[ "${domain}" == .* ]]; then
      [[ "${name}" == *"${domain}" ]] && return 0
    elif [[ "${name}" == "${domain}" || "${name}" == *".${domain}" ]]; then
      return 0
    fi
  done <<< "${permitted}"
  return 1
}

## Why the existing root CA must be replaced, or nothing when it is fine.
function rollCaReplacementReason() {
  local text domain
  text="$(openssl x509 -noout -text -in "${ROLL_CA_CERT}")" \
    || fatal "Cannot read ${ROLL_CA_CERT}. Run 'roll install --regenerate-ca' to replace it."

  if ! grep -q 'X509v3 Name Constraints' <<< "${text}"; then
    echo "is not limited to .test domains"
    return 0
  fi

  domain="$(rollServiceDomain)"
  if ! isNamePermittedByRollCa "${domain}" "$(rollCaPermittedDomains)"; then
    echo "does not cover ROLL_SERVICE_DOMAIN=${domain}"
  fi
}

## The certificate's SHA-1 fingerprint as hex without colons, the form `security -Z` takes.
function rollCertSha1() {
  openssl x509 -noout -fingerprint -sha1 -in "$1" | sed -e 's/^.*=//' -e 's/://g'
}

## The trust store this host uses: darwin, fedora, debian or none.
function rollCaTrustStore() {
  if [[ "${OSTYPE}" == darwin* ]]; then
    echo darwin
  elif [[ "${OSTYPE}" == linux* && -d "$(dirname "${ROLL_CA_ANCHOR_FEDORA}")" ]]; then
    echo fedora
  elif [[ "${OSTYPE}" == linux* && -d "$(dirname "${ROLL_CA_ANCHOR_DEBIAN}")" ]]; then
    echo debian
  else
    echo none
  fi
}

function isRollCaTrusted() {
  case "$(rollCaTrustStore)" in
    darwin) security dump-trust-settings -d 2>/dev/null | grep -q "${ROLL_CA_COMMON_NAME_PREFIX}" ;;
    fedora) [[ -f "${ROLL_CA_ANCHOR_FEDORA}" ]] ;;
    debian) [[ -f "${ROLL_CA_ANCHOR_DEBIAN}" ]] ;;
    *) return 1 ;;
  esac
}

## Succeeds when the macOS system keychain holds the certificate with this SHA-1 fingerprint.
function isInDarwinKeychain() {
  security find-certificate -a -Z -c "${ROLL_CA_COMMON_NAME_PREFIX}" "${ROLL_CA_KEYCHAIN_DARWIN}" 2>/dev/null \
    | grep -q "SHA-1 hash: $1"
}

## Add the given CA certificate to the system trust store. With --replace, the anchor file it overwrites
## held another CA, so the store is rebuilt rather than updated.
function trustRollCa() {
  local cert="$1" mode="${2:-}"
  case "$(rollCaTrustStore)" in
    darwin)
      sudo security add-trusted-cert -d -r trustRoot -k "${ROLL_CA_KEYCHAIN_DARWIN}" "${cert}"
      ;;
    fedora)
      sudo cp "${cert}" "${ROLL_CA_ANCHOR_FEDORA}" && sudo update-ca-trust
      ;;
    debian)
      if [[ "${mode}" == "--replace" ]]; then
        sudo cp "${cert}" "${ROLL_CA_ANCHOR_DEBIAN}" && sudo update-ca-certificates --fresh
      else
        sudo cp "${cert}" "${ROLL_CA_ANCHOR_DEBIAN}" && sudo update-ca-certificates
      fi
      ;;
    *)
      if [[ "${OSTYPE}" == linux* ]]; then
        warning "Could not detect a supported CA trust store (Fedora/CentOS or Debian/Ubuntu) on this" \
          "Linux distribution. Trust the root certificate manually: ${cert}" \
          "See https://epartment.github.io/rolldev/configuration/dns-resolver.html for details."
      fi
      ;;
  esac
}

## Create whatever part of the root CA is missing, with the key readable by its owner only.
function createRollCa() {
  mkdir -p "${ROLL_CA_DIR}"/{certs,crl,newcerts,private} || return 1
  [[ -f "${ROLL_CA_DIR}/index.txt" ]] || touch "${ROLL_CA_DIR}/index.txt" || return 1
  [[ -f "${ROLL_CA_DIR}/serial" ]] || echo "${ROLL_CA_FIRST_SERIAL}" > "${ROLL_CA_DIR}/serial" || return 1
  secureRollCaKey || return 1

  if [[ ! -f "${ROLL_CA_KEY}" ]]; then
    info "Generating private key for local root certificate"
    (umask 077 && openssl genrsa -out "${ROLL_CA_KEY}" "${ROLL_CA_KEY_BITS}") || return 1
  fi

  if [[ ! -f "${ROLL_CA_CERT}" ]]; then
    local subject="${ROLL_CA_COMMON_NAME_PREFIX} ($(hostname -s))" constraints
    constraints="$(rollCaNameConstraints)" || return 1
    info "Signing root certificate '${subject}'"
    openssl req -new -x509 -days "${ROLL_CA_VALIDITY_DAYS}" -sha256 -extensions v3_ca \
      -config "${ROLL_DIR}/config/openssl/rootca.conf" \
      -addext "nameConstraints=${constraints}" \
      -key "${ROLL_CA_KEY}" \
      -out "${ROLL_CA_CERT}" \
      -subj "${ROLL_CERT_SUBJECT_PREFIX}/CN=${subject}" || return 1
  fi
  secureRollCaKey
}

## Repair the CA key permissions. Run on every install: older installs left the key to the umask.
function secureRollCaKey() {
  if [[ -d "${ROLL_CA_DIR}/private" ]]; then
    chmod 700 "${ROLL_CA_DIR}/private" || return 1
  fi
  if [[ -f "${ROLL_CA_KEY}" ]]; then
    chmod 600 "${ROLL_CA_KEY}" || return 1
  fi
}

## Sign a certificate for <name>.key.pem with the root CA.
## usage: issueRollCertificate <name> <subjectAltName list, e.g. DNS:a.test,DNS:*.a.test>
function issueRollCertificate() {
  local name="$1" san_list="$2"
  local base="${ROLL_SSL_DIR}/certs/${name}"
  local extensions
  extensions="$(cat "${ROLL_DIR}/config/openssl/certificate.conf")
extendedKeyUsage = serverAuth,clientAuth
subjectAltName = ${san_list}" || return 1

  openssl req -new -sha256 -config <(printf '%s\n' "${extensions}") \
    -key "${base}.key.pem" \
    -out "${base}.csr.pem" \
    -subj "${ROLL_CERT_SUBJECT_PREFIX}/CN=${name}" || return 1

  openssl x509 -req -days "${ROLL_CERT_VALIDITY_DAYS}" -sha256 -extensions v3_req \
    -extfile <(printf '%s\n' "${extensions}") \
    -CA "${ROLL_CA_CERT}" \
    -CAkey "${ROLL_CA_KEY}" \
    -CAserial "${ROLL_CA_DIR}/serial" \
    -in "${base}.csr.pem" \
    -out "${base}.crt.pem"
}

function generateRollCertificateKey() {
  (umask 077 && openssl genrsa -out "${ROLL_SSL_DIR}/certs/$1.key.pem" "${ROLL_CERT_KEY_BITS}")
}

## The subjectAltName list of a certificate in the form issueRollCertificate takes.
function rollCertificateSans() {
  openssl x509 -noout -text -in "$1" | awk '
    /X509v3 Subject Alternative Name/ {
      getline
      gsub(/^[ \t]+|[ \t]+$/, ""); gsub(/IP Address:/, "IP:"); gsub(/, /, ",")
      print
      exit
    }
  '
}

function isRollTraefikRunning() {
  [[ "$(docker container inspect --format '{{.State.Running}}' traefik 2>/dev/null)" == "true" ]]
}

## Re-sign every certificate under ~/.roll/ssl/certs with the current root CA, keeping its key and its
## names, and warn about names the new CA may not issue for. Writes openssl's output to the given log.
function resignRollCertificates() {
  local log="$1" cert name sans outside permitted
  permitted="$(rollCaPermittedDomains)" || return 1
  for cert in "${ROLL_SSL_DIR}/certs/"*.crt.pem; do
    [[ -f "${cert}" ]] || continue
    name="${cert##*/}"
    name="${name%.crt.pem}"
    sans="$(rollCertificateSans "${cert}")"
    if [[ -z "${sans}" ]]; then
      sans="DNS:${name},DNS:*.${name}"
    fi

    if [[ ! -f "${ROLL_SSL_DIR}/certs/${name}.key.pem" ]]; then
      generateRollCertificateKey "${name}" >>"${log}" 2>&1 || return 1
    fi
    if ! issueRollCertificate "${name}" "${sans}" >>"${log}" 2>&1; then
      error "Could not re-sign ${cert}; openssl output is in ${log}."
      return 1
    fi

    outside="$(rollSansOutside "${sans}" "${permitted}")"
    if [[ -n "${outside}" ]]; then
      warning "Certificate ${name} covers names the root CA may not issue for (${outside});" \
        "browsers will reject it for those names."
    fi
  done
}

## Replace the trusted CA: trust the new one, then remove the old one. ROLL_CA_OLD_TRUSTED records
## whether a RollDev CA was trusted before, for rollbackRollCa. On macOS that is known by name only, so
## it may be another RollDev CA (an earlier install, another hostname) rather than the old one: failing
## to remove the old one's trust settings is reported, not fatal.
function replaceRollCaTrust() {
  local old_cert="$1" old_sha1
  case "$(rollCaTrustStore)" in
    darwin)
      old_sha1="$(rollCertSha1 "${old_cert}")" || return 1
      trustRollCa "${ROLL_CA_CERT}" || return 1
      if [[ "${ROLL_CA_OLD_TRUSTED}" == 1 ]] && ! sudo security remove-trusted-cert -d "${old_cert}"; then
        warning "Could not remove the trust settings of the previous CA (SHA-1 ${old_sha1}); check" \
          "Keychain Access for '${ROLL_CA_COMMON_NAME_PREFIX}' entries."
      fi
      if isInDarwinKeychain "${old_sha1}"; then
        sudo security delete-certificate -Z "${old_sha1}" "${ROLL_CA_KEYCHAIN_DARWIN}" || return 1
      fi
      ;;
    *)
      trustRollCa "${ROLL_CA_CERT}" --replace || return 1
      ;;
  esac
}

## Put the backed-up CA and certificates back, and the old CA back into the trust store.
function rollbackRollCa() {
  local backup="$1" new_sha1 failed
  trap '' INT TERM
  error "Replacing the root CA failed; restoring the previous CA and certificates."

  if [[ -f "${ROLL_CA_CERT}" ]] && ! cmp -s "${ROLL_CA_CERT}" "${backup}/rootca/certs/ca.cert.pem"; then
    case "$(rollCaTrustStore)" in
      darwin)
        new_sha1="$(rollCertSha1 "${ROLL_CA_CERT}")"
        if isInDarwinKeychain "${new_sha1}"; then
          sudo security remove-trusted-cert -d "${ROLL_CA_CERT}" \
            || warning "Could not remove the trust settings of the new CA."
          sudo security delete-certificate -Z "${new_sha1}" "${ROLL_CA_KEYCHAIN_DARWIN}" \
            || warning "Could not remove the new CA (SHA-1 ${new_sha1}) from ${ROLL_CA_KEYCHAIN_DARWIN}."
        fi
        if [[ "${ROLL_CA_OLD_TRUSTED}" == 1 ]] && ! isRollCaTrusted; then
          trustRollCa "${backup}/rootca/certs/ca.cert.pem" \
            || warning "Could not trust the previous CA again; run 'roll install' to retry."
        fi
        ;;
      fedora|debian)
        if [[ "${ROLL_CA_OLD_TRUSTED}" == 1 ]]; then
          trustRollCa "${backup}/rootca/certs/ca.cert.pem" --replace \
            || warning "Could not trust the previous CA again; run 'roll install' to retry."
        fi
        ;;
    esac
  fi

  ## Move the half-replaced files aside and rename the backup back: the backup lives in the same
  ## directory, so each step is a rename and the previous CA is never deleted before it is back.
  failed="${backup}/failed"
  if ! mkdir -p "${failed}" \
    || { [[ -e "${ROLL_CA_DIR}" ]] && ! mv "${ROLL_CA_DIR}" "${failed}/rootca"; } \
    || { [[ -e "${ROLL_SSL_DIR}/certs" ]] && ! mv "${ROLL_SSL_DIR}/certs" "${failed}/certs"; } \
    || ! mv "${backup}/rootca" "${ROLL_CA_DIR}" \
    || { [[ -d "${backup}/certs" ]] && ! mv "${backup}/certs" "${ROLL_SSL_DIR}/certs"; }
  then
    trap - INT TERM
    error "Could not put the previous CA back. It is in ${backup}: move rootca and certs from there" \
      "back into ${ROLL_SSL_DIR}."
    return 1
  fi
  rm -rf "${backup}"
  trap - INT TERM
  secureRollCaKey
}

## Replace an existing root CA with a constrained one, trust it instead of the old one and re-sign every
## certificate. Backs everything up first; on any failure, or on Ctrl-C, the old CA and certificates are
## restored and trusted again.
## usage: migrateRollCa [reason the old CA must be replaced; empty when replaced on request]
function migrateRollCa() {
  local reason="$1" backup count=0 cert
  for cert in "${ROLL_SSL_DIR}/certs/"*.crt.pem; do
    [[ -f "${cert}" ]] && count=$((count + 1))
  done

  if [[ -n "${reason}" ]]; then
    warning "The RollDev root CA ${reason}. It is trusted system-wide, so its key can issue certificates" \
      "this machine accepts for any website."
  fi
  info "Replacing the root CA with a new one limited to .test domains and ROLL_SERVICE_DOMAIN. This will:"
  info "  - ask for sudo to remove the old CA from the system trust store and trust the new one"
  info "  - re-sign the ${count} certificate(s) in ${ROLL_SSL_DIR}/certs, keeping their names and keys"
  info "  - restart traefik if it is running"
  info "Restart open browsers if they keep rejecting *.test sites, and restart running environments"
  info "('roll env restart') so their containers trust the new CA."

  if isRollCaTrusted; then
    ROLL_CA_OLD_TRUSTED=1
  else
    ROLL_CA_OLD_TRUSTED=0
  fi

  backup="$(mktemp -d "${ROLL_SSL_DIR}/.ca-backup.XXXXXX")" || return 1
  ROLL_CA_BACKUP_DIR="${backup}"
  chmod 700 "${backup}"
  cp -Rp "${ROLL_CA_DIR}" "${backup}/rootca" || { rm -rf "${backup}"; return 1; }
  if [[ -d "${ROLL_SSL_DIR}/certs" ]]; then
    cp -Rp "${ROLL_SSL_DIR}/certs" "${backup}/certs" || { rm -rf "${backup}"; return 1; }
  fi

  trap 'rollbackRollCa "${ROLL_CA_BACKUP_DIR}"; exit 130' INT TERM
  if ! replaceRollCaFiles "${backup}" || ! replaceRollCaTrust "${backup}/rootca/certs/ca.cert.pem"; then
    rollbackRollCa "${backup}"
    return 1
  fi
  trap - INT TERM

  rm -rf "${backup}"
  success "The root CA is now limited to .test domains; ${count} certificate(s) re-signed."

  restartRollTraefik
}

## Restart traefik, when it runs, so it serves the re-signed certificates. Uses docker directly because
## `roll svc restart` would re-enter assertRollDevInstall while the install that called this still runs.
function restartRollTraefik() {
  if isRollTraefikRunning; then
    info "Restarting traefik to load the re-signed certificates"
    docker restart traefik >/dev/null || warning "Could not restart traefik; run 'roll svc restart traefik'."
  fi
}

function replaceRollCaFiles() {
  local backup="$1"
  rm -f "${ROLL_CA_KEY}" "${ROLL_CA_CERT}" || return 1
  createRollCa || return 1
  info "Re-signing certificates"
  resignRollCertificates "${backup}/openssl.log"
}

## Make sure the root CA exists, is constrained and is trusted.
## usage: ensureRollCa [--regenerate]
function ensureRollCa() {
  local regenerate="${1:-}" reason=""

  if [[ ! -f "${ROLL_CA_CERT}" ]]; then
    createRollCa || fatal "Could not create the root CA in ${ROLL_CA_DIR}."
    rm -f "${ROLL_CA_MIGRATION_PENDING}"
  else
    reason="$(rollCaReplacementReason)"
    if [[ "${regenerate}" == "--regenerate" ]]; then
      migrateRollCa "${reason}" || fatal "The root CA was not replaced."
      rm -f "${ROLL_CA_MIGRATION_PENDING}"
    elif [[ -n "${reason}" ]] && isInteractive && [[ -n "$(rollCertificatesOutsideNewCa)" ]]; then
      ## A constrained CA would break these certificates, so replacing it is the user's call
      warning "The RollDev root CA ${reason}, so its key can issue certificates this machine trusts for" \
        "any website. It was not replaced automatically, because a CA limited to .test and" \
        "ROLL_SERVICE_DOMAIN could not issue these existing certificates, and browsers would reject" \
        "them for the names listed:"
      rollCertificatesOutsideNewCa | while IFS= read -r line; do warning "  ${line}"; done
      warning "Move those sites to .test names, then run 'roll install --regenerate-ca'."
    elif [[ -n "${reason}" ]] && isInteractive; then
      if migrateRollCa "${reason}"; then
        rm -f "${ROLL_CA_MIGRATION_PENDING}"
      else
        error "The previous root CA is still in use. The next interactive 'roll svc' command retries;" \
          "'roll install --regenerate-ca' retries now."
        touch "${ROLL_CA_MIGRATION_PENDING}"
      fi
    elif [[ -n "${reason}" ]]; then
      warning "The RollDev root CA ${reason}, so its key can issue certificates this machine trusts for" \
        "any website. Replacing it needs sudo and re-signs every certificate, so it is skipped without a" \
        "terminal. Run 'roll install --regenerate-ca' to replace it; the next interactive 'roll svc'" \
        "command also does."
      touch "${ROLL_CA_MIGRATION_PENDING}"
    else
      rm -f "${ROLL_CA_MIGRATION_PENDING}"
    fi
  fi

  secureRollCaKey || fatal "Could not restrict the permissions of ${ROLL_CA_KEY}."

  if [[ "$(rollCaTrustStore)" == "none" ]]; then
    trustRollCa "${ROLL_CA_CERT}"
  elif ! isRollCaTrusted; then
    info "Trusting root certificate (requires sudo privileges)"
    trustRollCa "${ROLL_CA_CERT}" || fatal "Could not add ${ROLL_CA_CERT} to the system trust store."
  fi
}

## The ssh_config stanza for the tunnel service. /etc/ssh/ssh_config is shared by every user, so the
## default key path keeps the `~` rather than this user's home directory.
function rollSshConfigStanza() {
  local key_path="${ROLL_TUNNEL_KEY}"
  if [[ "${ROLL_HOME_DIR}" == "${HOME}/.roll" ]]; then
    # shellcheck disable=SC2088  # the literal ~ is for ssh, which expands it per user
    key_path="~/.roll/tunnel/ssh_key"
  fi
  cat <<-EOT

	## ROLL START ##
	Host ${ROLL_TUNNEL_HOST}
	HostName 127.0.0.1
	User user
	Port ${ROLL_TUNNEL_PORT}
	IdentityFile ${key_path}
	## ROLL END ##
	EOT
}

function installSshConfig() {
  if ! grep '## ROLL START ##' /etc/ssh/ssh_config >/dev/null; then
    info "Configuring sshd tunnel in host ssh_config (requires sudo privileges)"
    info "Note: a system upgrade can erase this addition to /etc/ssh/ssh_config; roll adds it again."
    rollSshConfigStanza | sudo tee -a /etc/ssh/ssh_config >/dev/null
  fi

  if [[ -f "${HOME}/.ssh/config" ]] \
    && grep 'Host \*' "${HOME}/.ssh/config" >/dev/null \
    && ! grep '## ROLL START ##' "${HOME}/.ssh/config" >/dev/null
  then
    warning "Conflicting configuration found in your ${HOME}/.ssh/config file." \
      "Add the following configuration to it:"
    >&2 rollSshConfigStanza
    >&2 echo ""
  fi
}

## Run `roll install` after a first install or an upgrade (bin/roll newer than .installed), and again
## while an earlier, non-interactive install left the root CA migration pending. The ssh_config check
## runs on every call: a system upgrade can reset /etc/ssh/ssh_config (macOS Catalina has been found
## to) and remove the tunnel settings.
function assertRollDevInstall() {
  if [[ ! -f "${ROLL_HOME_DIR}/.installed" ]] \
    || [[ "${ROLL_HOME_DIR}/.installed" -ot "${ROLL_DIR}/bin/roll" ]]
  then
    local updating=0
    if [[ -f "${ROLL_HOME_DIR}/.installed" ]]; then
      updating=1
      info "Updating roll"
    else
      info "Starting initialization"
    fi

    "${ROLL_DIR}/bin/roll" install

    if [[ "${updating}" == 1 ]]; then
      info "Update complete"
    else
      info "Initialization complete"
    fi
    date > "${ROLL_HOME_DIR}/.installed"
  elif [[ -f "${ROLL_CA_MIGRATION_PENDING}" ]] && isInteractive; then
    "${ROLL_DIR}/bin/roll" install
  fi

  installSshConfig
}
