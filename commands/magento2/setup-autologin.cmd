#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## The autologin account is the same in every installation on purpose: ROLL_ADMIN_AUTOLOGIN prefills
## the admin login form and the one-time code from these values, so nobody has to look them up. They
## exist only in a developer's own local environment (the project is served on a .test domain behind
## the local proxy) and must never be reused on a server that anyone else can reach.
LOCALADMIN_USER="localadmin"
LOCALADMIN_PASSWORD="admin123"
LOCALADMIN_EMAIL="localadmin@roll.test"
LOCALADMIN_TFA_SECRET="LAJWZZTAI4KAHY7NBS6NOM3BDZK62IPDT3U5ARGXCJ4WVG7PJSG37FC4XODYWV2UNYMQG3LVMEUTIHO52FQGZU4Z462VNWYKPOM23M2YZNWAJW732RTNAVTQ2APUV64BPBJZKT7I4CAT62KLFEP5DZLWINPZ3JVOWJ6CPOAA77RSFK2PAG6YPS4VP55WYX5BPTX4Z7P6EZ4CY"

## Locate and load environment configuration
ROLL_ENV_PATH="$(locateEnvPath)" || fatal "Failed to locate environment path"
loadEnvConfig "${ROLL_ENV_PATH}" || fatal "Failed to load environment configuration"
assertDockerRunning

## Error handling
trap 'error "An error occurred."; exit 1' ERR

## Check if the environment type is Magento 2
if [[ "${ROLL_ENV_TYPE}" != "magento2" ]]; then
    fatal "This command is only working for Magento 2 projects"
fi

info "Confirming n98-magerun2 is installed..."
if ! "${ROLL_DIR}/bin/roll" magerun > /dev/null 2>&1; then
    fatal "n98-magerun2 is not installed."
fi

## Check and create the autologin admin if it doesn't exist
LOCALADMIN_EXISTS=$("${ROLL_DIR}/bin/roll" magerun admin:user:list | grep "${LOCALADMIN_USER}" || echo '')
if [[ -z "${LOCALADMIN_EXISTS}" ]]; then
    info "Setup user account ${LOCALADMIN_USER}..."
    if ! "${ROLL_DIR}/bin/roll" magerun --no-interaction admin:user:create --admin-user "${LOCALADMIN_USER}" --admin-password "${LOCALADMIN_PASSWORD}" --admin-email "${LOCALADMIN_EMAIL}" --admin-firstname "Local" --admin-lastname "Admin"; then
        fatal "Failed to create admin user."
    fi
fi

## TFA Module check and configuration
TFA_MODULE_ENABLED=$("${ROLL_DIR}/bin/roll" magento module:status --enabled | grep Magento_TwoFactorAuth || echo '')
if [[ -n "${TFA_MODULE_ENABLED}" ]]; then
    FORCE_TFA_PROVIDER_EXISTS=$("${ROLL_DIR}/bin/roll" magento config:show twofactorauth/general/force_providers | grep "google" || echo '')
    if [[ -z "${FORCE_TFA_PROVIDER_EXISTS}" ]]; then
        info "Force google as default TFA Provider"
        if ! "${ROLL_DIR}/bin/roll" magento config:set twofactorauth/general/force_providers google; then
            fatal "Failed to force google as the TFA provider."
        fi
    fi
    info "Setting autologin 2fa code"
    if ! "${ROLL_DIR}/bin/roll" magento security:tfa:google:set-secret "${LOCALADMIN_USER}" "${LOCALADMIN_TFA_SECRET}"; then
        fatal "Failed to set 2fa code."
    fi
fi

## Final instructions
boxsuccess "Operation Completed Successfully!" \
"" \
"Next Steps:" \
"" \
"1. Enable Automatic Admin Login:" \
"   Edit your .env.roll configuration file." \
"   Add the following line:" \
"" \
"     ROLL_ADMIN_AUTOLOGIN=1" \
"" \
"2. Refresh Admin Login:" \
"" \
"   If you ran this due to an admin login issue," \
"   simply refresh the login page to apply the changes."
