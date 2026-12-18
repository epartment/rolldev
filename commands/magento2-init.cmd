#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## `magento2-init` is on roll's ROLL_CMD_ANYARGS list, so a --help argument reaches this script in
## "$@" instead of being handled by roll. Render the help file here, before any project directory
## is created; re-invoking `roll magento2-init --help` would land right back here.
for arg in "$@"; do
    case "${arg}" in
        -h|--help) source "${ROLL_DIR}/commands/usage.cmd" ;;
    esac
done

source "${ROLL_DIR}/utils/magento2-init.sh"

## Default Magento version (minimum supported: 2.4.6)
DEFAULT_MAGENTO_VERSION="2.4.x"

## Extract parameters
PROJECT_NAME="${ROLL_PARAMS[0]:-}"
MAGENTO_VERSION="${ROLL_PARAMS[1]:-$DEFAULT_MAGENTO_VERSION}"
TARGET_DIR="${ROLL_PARAMS[2]:-}"

## Phase: resolve version -- validate arguments
m2initValidateArguments

## Phase: create project -- resolve the target directory and create it
m2initResolveTargetDir

success "Initializing Magento 2 project: ${PROJECT_NAME}"
info "Magento version: ${MAGENTO_VERSION}"
info "Target directory: ${TARGET_DIR}"

m2initCreateProjectDirectory

## Phase: resolve version (software versions) -- determine compatible software versions
m2initStep 2 "Determining compatible software versions..."
m2initResolveSoftwareVersions "${MAGENTO_VERSION}"

## Phase: write env -- initialize the environment and align .env.roll with the resolved versions
m2initWriteEnvConfig

## Phase: install -- certificate, environment start, Magento source, setup, configuration, admin user
m2initSignCertificate
m2initStartEnvironment
m2initInstallMagentoSource
m2initSetupMagento
m2initConfigureMagento
m2initReindexMagento
m2initCreateAdminUser

m2initPrintSummary
