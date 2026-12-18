#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

source "${ROLL_DIR}/utils/install.sh"

## Default global service toggles written into ~/.roll/.env when the key is not mentioned there yet.
## usage: writeGlobalServiceDefault <key> <value> <comment>
function writeGlobalServiceDefault() {
  local key="$1" value="$2" comment="$3" env_file="${ROLL_HOME_DIR}/.env"
  if [[ -f "${env_file}" ]] && grep -q -e "${key}" "${env_file}"; then
    return 0
  fi
  if [[ -s "${env_file}" ]]; then
    echo "" >> "${env_file}"
  fi
  printf '# %s\n%s=%s\n' "${comment}" "${key}" "${value}" >> "${env_file}"
}

## Point .test at dnsmasq. macOS only: Linux has no per-TLD resolver like /etc/resolver/test.
function installTestResolver() {
  if [[ "${OSTYPE}" != darwin* ]]; then
    warning "Manual configuration required for Automatic DNS resolution: https://epartment.github.io/rolldev/configuration/dns-resolver.html"
    return 0
  fi
  if [[ ! -f /etc/resolver/test ]]; then
    info "Configuring resolver for .test domains (requires sudo privileges)"
    if [[ ! -d /etc/resolver ]]; then
      sudo mkdir /etc/resolver
    fi
    echo "nameserver 127.0.0.1" | sudo tee /etc/resolver/test >/dev/null
  fi
}

## The key pair the tunnel (sshd) service authenticates with. Bind mounts are native on Linux, so the
## public key, mounted as the tunnel's authorized_keys file, must be owned by root there.
function installTunnelKey() {
  if [[ ! -f "${ROLL_TUNNEL_KEY}" ]]; then
    info "Generating rsa key pair for tunnel into sshd service"
    mkdir -p "$(dirname "${ROLL_TUNNEL_KEY}")"
    ssh-keygen -b "${ROLL_TUNNEL_KEY_BITS}" -t rsa -f "${ROLL_TUNNEL_KEY}" -N "" -C "user@${ROLL_TUNNEL_HOST}"
  fi
  if [[ "${OSTYPE}" == linux* ]] && [[ "$(stat -c '%U' "${ROLL_TUNNEL_KEY}.pub")" != "root" ]]; then
    sudo chown root:root "${ROLL_TUNNEL_KEY}.pub"
  fi
}

regenerate_ca=""
for arg in "${ROLL_PARAMS[@]}" "$@"; do
  case "${arg}" in
    --regenerate-ca)
      regenerate_ca="--regenerate"
      ;;
    -h|--help)
      source "${ROLL_DIR}/commands/usage.cmd"
      ;;
    *)
      fatal "Unsupported argument ${arg}; see 'roll install --help'."
      ;;
  esac
done

loadGlobalServiceConfig
ensureRollCa ${regenerate_ca}
installTestResolver
installTunnelKey

## Without it, docker creates the mounted composer directory as root:root and composer inside the
## environments cannot write to it.
mkdir -p "${ROLL_COMPOSER_DIR}"

installSshConfig

writeGlobalServiceDefault ROLL_SERVICE_STARTPAGE 1 'Set to "0" to disable global startpage service'
writeGlobalServiceDefault ROLL_SERVICE_PORTAINER 1 'Set to "1" to enable global Portainer service'

## gum backs every interactive prompt. This is a warning rather than a hard requirement: installing
## roll on a machine that only ever drives it with flags must not be blocked by a missing gum, and
## the prompts themselves check for it when they are actually reached.
checkGum
