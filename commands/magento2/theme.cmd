#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

ROLL_ENV_PATH="$(locateEnvPath)" || exit $?
loadEnvConfig "${ROLL_ENV_PATH}" || exit $?
assertDockerRunning

if [[ "${ROLL_ENV_TYPE}" != "magento2" ]]; then
    fatal "This command is only available for Magento 2 projects"
fi

FPM_CONTAINER=$("${ROLL_DIR}/bin/roll" env ps -q "${ROLL_ENV_SHELL_CONTAINER}")
if [[ ! ${FPM_CONTAINER} ]]; then
    fatal "Your project is not running. Please use \`roll start\` to start your project."
fi

## theme discovery is rooted at the project's app/design/frontend, never at $PWD - otherwise
## running the command from any directory but the project root reports no themes at all
THEME_ROOT="${ROLL_ENV_PATH}/app/design/frontend"

## a theme is Vendor/name, so its package.json and Gulpfile.js sit three levels down; bounding both
## searches keeps dependencies under node_modules from being listed as themes
INSTALL_THEMES=($(find "${THEME_ROOT}" -maxdepth 3 -name 'package.json' 2>/dev/null \
    | sed -e 's#/package\.json$##' -e "s#^${THEME_ROOT}/##"))
AVAILABLE_THEMES=($(find "${THEME_ROOT}" -maxdepth 3 -name 'Gulpfile.js' 2>/dev/null \
    | sed -e 's#/Gulpfile\.js$##' -e "s#^${THEME_ROOT}/##"))

NODE_PACKAGE_MANAGER=${ROLL_NODE_PACKAGE_MANAGER:-yarn}

## Which build a theme uses is a property of that theme, not of the project: a project can hold a
## boilerplate theme with Yarn scripts alongside older Gulpfile-only themes, and one global flag
## would send `yarn run dev` at themes that only have a Gulp build. ROLL_YARN_INSTEAD_OF_GULP
## remains a project-wide override, in both directions, when it is set at all.
function usesYarnBuild() {
    local theme="$1"

    if [[ -n "${ROLL_YARN_INSTEAD_OF_GULP:-}" ]]; then
        [[ "${ROLL_YARN_INSTEAD_OF_GULP}" == "1" ]] && return 0
        return 1
    fi

    case "${theme}" in
        *Epartment/boilerplate*) return 0 ;;
    esac

    return 1
}

## The theme sources as the container sees them; THEME_ROOT is the same tree on the host
THEME_CONTAINER_ROOT="/var/www/html/app/design/frontend"

## runInTheme <theme> <interactive: 1|0> <command>...
## Run a command as www-data in the theme's directory inside the shell container. Without a TTY
## (-T) unless the command is a long-running one the user watches, such as a watch build.
function runInTheme() {
    local theme="$1" interactive="$2"
    shift 2
    local flags=(-u www-data --workdir "${THEME_CONTAINER_ROOT}/${theme}")

    [[ "${interactive}" == "1" ]] || flags=(-T "${flags[@]}")

    "${ROLL_DIR}/bin/roll" env exec "${flags[@]}" "${ROLL_ENV_SHELL_CONTAINER}" "$@"
}

function installTheme() {
    local theme="$1"

    runInTheme "${theme}" 0 "${NODE_PACKAGE_MANAGER}" install
    info "Rebuilding node-sass package..."
    runInTheme "${theme}" 0 npm rebuild node-sass
}

function buildTheme() {
    local theme="$1"

    if usesYarnBuild "${theme}"; then
        runInTheme "${theme}" 0 yarn run dev
    else
        runInTheme "${theme}" 0 gulp build
    fi
}

function watchTheme() {
    local theme="$1"

    if usesYarnBuild "${theme}"; then
        runInTheme "${theme}" 1 yarn run watch
    else
        runInTheme "${theme}" 1 gulp watch
    fi
}

function buildAll() {
    local theme_dir=""

    ## Both lists empty means every loop below is a no-op, so `roll theme all` would print not one
    ## line and exit 0 - a project with no frontend build at all looking exactly like a successful
    ## build. The interactive branch already refuses that case; this keeps `all` consistent with it.
    if (( ${#INSTALL_THEMES[@]} == 0 && ${#AVAILABLE_THEMES[@]} == 0 )); then
        fatal "No themes found - no Gulpfile.js and no theme package.json under ${THEME_ROOT}. Nothing was built."
    fi

    for theme_dir in "${INSTALL_THEMES[@]}"; do
        installTheme "${theme_dir}"
    done

    for theme_dir in "${AVAILABLE_THEMES[@]}"; do
        buildTheme "${theme_dir}"
    done

    return 0
}

if (( ${#ROLL_PARAMS[@]} == 0 )); then
    ## interactive: nothing to build was named on the command line
    if (( ${#AVAILABLE_THEMES[@]} == 0 )); then
        fatal "No themes with a Gulpfile.js were found under ${THEME_ROOT}."
    fi

    if (( ${#AVAILABLE_THEMES[@]} == 1 )); then
        SELECTED_THEME="${AVAILABLE_THEMES[0]}"
    else
        promptChoose SELECTED_THEME "roll theme <vendor/name> build|watch" \
            "Which theme do you want to build or watch?" "${AVAILABLE_THEMES[@]}"
    fi
elif [[ "${ROLL_PARAMS[0]}" == "all" ]]; then
    SELECTED_THEME="all"
else
    SELECTED_THEME="${ROLL_PARAMS[0]}"
    if ! containsElement "${SELECTED_THEME}" "${AVAILABLE_THEMES[@]}"; then
        fatal "Theme '${SELECTED_THEME}' was not found under ${THEME_ROOT}."
    fi
fi

if [[ "${SELECTED_THEME}" == "all" ]]; then
    buildAll
    exit 0
fi

ACTION="${ROLL_PARAMS[1]:-}"
promptChoose ACTION "roll theme ${SELECTED_THEME} build|watch" \
    "Do you want to build or watch ${SELECTED_THEME}?" "build" "watch"

if [[ "${ACTION}" != "build" && "${ACTION}" != "watch" ]]; then
    fatal "Unknown action '${ACTION}'; expected 'build' or 'watch'."
fi

buildTheme "${SELECTED_THEME}"

if [[ "${ACTION}" == "watch" ]]; then
    watchTheme "${SELECTED_THEME}"
fi
