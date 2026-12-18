#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Interactive prompts and styled output, all of it gum-backed.
##
## Every prompt in this file follows one rule: a value supplied by a flag or an environment variable
## wins, gum runs only when there is a terminal to run it in, and anything else is a hard error that
## names the flag which would have supplied the value. gum has no non-interactive mode - `gum choose`
## and `gum input` open /dev/tty directly and exit 1 when there is no terminal, and piping into them
## supplies options rather than an answer - so a prompt must never be reached to obtain a value that
## was not already resolvable without one. That is what makes roll drivable from a script, a CI job
## or an AI assistant.
##
## The plain messaging helpers in core.sh (fatal/error/warning/info/success) stay gum-free on
## purpose: they have to work in pipes and CI, where gum is neither present nor wanted.

## Minimum gum with the uniform exit-code contract: 0 chosen, 1 cancelled with ESC, 130 Ctrl-C.
ROLL_GUM_REQUIRE="0.14.0"

## Is there a terminal on both ends? gum needs one; nothing here may assume it.
function isInteractive() {
    [[ -t 0 && -t 1 ]]
}

## Per-platform install instructions, shared by the lazy assertGum below and by `roll install`.
function gumInstallHint() {
    >&2 cat <<'EOF'

    macOS:          brew install gum
    Debian/Ubuntu:  sudo mkdir -p /etc/apt/keyrings \
                      && curl -fsSL https://repo.charm.sh/apt/gpg.key \
                         | sudo gpg --dearmor -o /etc/apt/keyrings/charm.gpg \
                      && echo 'deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *' \
                         | sudo tee /etc/apt/sources.list.d/charm.list \
                      && sudo apt update && sudo apt install gum
    Fedora/RHEL:    sudo dnf install gum
    Arch:           sudo pacman -S gum
    Anywhere:       download a binary from https://github.com/charmbracelet/gum/releases

EOF
}

## The installed gum version, empty when gum is absent or does not report one.
function gumVersion() {
    local installed=""
    command -v gum >/dev/null 2>&1 || return 0
    installed="$(gum --version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1)" || true
    echo "${installed}"
}

## Non-fatal check for `roll install`: report gum's state and move on. Installing roll on a machine
## that never runs an interactive prompt must not be blocked by a missing gum.
function checkGum() {
    local installed=""
    installed="$(gumVersion)"

    if [[ -z "${installed}" ]]; then
        warning "gum is not installed. Interactive prompts (env-init, backup, restore) will not work"
        warning "until it is; non-interactive use with flags is unaffected."
        gumInstallHint
        return 0
    fi

    if ! versionAtLeast "${installed}" "${ROLL_GUM_REQUIRE}"; then
        warning "gum ${installed} is older than the required ${ROLL_GUM_REQUIRE}; please upgrade it."
        gumInstallHint
        return 0
    fi

    success "gum ${installed} found."
    return 0
}

## Called lazily by the wrappers below, never at startup: a non-interactive invocation of a command
## that happens not to prompt must keep working on a machine with no gum installed.
function assertGum() {
    if ! command -v gum >/dev/null 2>&1; then
        error "This prompt needs \`gum\`, which is not installed."
        gumInstallHint
        fatal "Install gum and try again, or supply the value non-interactively."
    fi

    local installed=""
    installed="$(gumVersion)"

    if [[ -z "${installed}" ]]; then
        warning "Could not determine the installed gum version; continuing."
        return 0
    fi

    if ! versionAtLeast "${installed}" "${ROLL_GUM_REQUIRE}"; then
        fatal "gum ${ROLL_GUM_REQUIRE} or newer is required (${installed} installed); please upgrade it."
    fi

    return 0
}

## handleGumCancel <status> <what>
## Turn a non-zero gum exit status into a message and an exit. ESC is 1 and Ctrl-C is 130; both mean
## the user chose not to answer, and 130 is propagated so a caller in a pipeline sees a real
## interrupt. Used as `value="$(gum ...)" || handleGumCancel $? "<what>"`.
function handleGumCancel() {
    local status="$1"
    local what="$2"

    if [[ ${status} -eq 130 ]]; then
        >&2 echo ""
        error "Cancelled."
        exit 130
    fi

    fatal "No ${what} selected."
}

## Explain how to supply a value when there is no terminal to ask on.
function fatalNoTty() {
    local what="$1"
    local how="$2"

    fatal "Cannot prompt for ${what}: no terminal attached. Supply it non-interactively with ${how}."
}

## promptInput <varname> <how-to-supply> <prompt> [placeholder]
## Leaves the variable untouched when it already holds a value.
function promptInput() {
    local var="$1" how="$2" prompt="$3" placeholder="${4:-}"
    local value=""

    if [[ -n "${!var:-}" ]]; then
        return 0
    fi

    if ! isInteractive; then
        fatalNoTty "${prompt}" "${how}"
    fi

    assertGum
    value="$(gum input --prompt "${prompt} " --placeholder "${placeholder}")" || handleGumCancel $? "value"

    if [[ -z "${value}" ]]; then
        fatal "No value entered."
    fi

    printf -v "${var}" '%s' "${value}"
    return 0
}

## promptChoose <varname> <how-to-supply> <header> <option>...
function promptChoose() {
    local var="$1" how="$2" header="$3"
    shift 3
    local value=""

    if [[ -n "${!var:-}" ]]; then
        return 0
    fi

    if (( $# == 0 )); then
        fatal "promptChoose called with no options for ${var}."
    fi

    if ! isInteractive; then
        fatalNoTty "${header}" "${how}"
    fi

    assertGum
    value="$(gum choose --header "${header}" -- "$@")" || handleGumCancel $? "option"

    printf -v "${var}" '%s' "${value}"
    return 0
}

## promptConfirm <how-to-supply> <question>
## Returns 0 for yes and 1 for no, so it reads naturally in an if. Ctrl-C still exits 130.
function promptConfirm() {
    local how="$1" question="$2"
    local status=0

    if ! isInteractive; then
        fatalNoTty "confirmation" "${how}"
    fi

    assertGum
    gum confirm "${question}" || status=$?

    if [[ ${status} -eq 130 ]]; then
        >&2 echo ""
        error "Cancelled."
        exit 130
    fi

    return "${status}"
}

## promptPassword <varname> <how-to-supply> <prompt> [confirm-prompt]
## When a confirm prompt is given the two entries must match. The value is never echoed and never
## becomes a process argument.
function promptPassword() {
    local var="$1" how="$2" prompt="$3" confirm_prompt="${4:-}"
    local value="" confirm=""

    if [[ -n "${!var:-}" ]]; then
        return 0
    fi

    if ! isInteractive; then
        fatalNoTty "a password" "${how}"
    fi

    assertGum
    value="$(gum input --password --prompt "${prompt} ")" || handleGumCancel $? "password"

    if [[ -z "${value}" ]]; then
        fatal "Password cannot be empty."
    fi

    if [[ -n "${confirm_prompt}" ]]; then
        confirm="$(gum input --password --prompt "${confirm_prompt} ")" || handleGumCancel $? "password"
        if [[ "${value}" != "${confirm}" ]]; then
            fatal "Passwords do not match."
        fi
    fi

    printf -v "${var}" '%s' "${value}"
    return 0
}

## Styled boxes. gum renders them when there is a terminal to render into; otherwise the plain
## renderer from core.sh is used, so piped and CI output stays clean ASCII.
function styledBox() {
    local color="$1"
    shift

    if ! isInteractive || ! command -v gum >/dev/null 2>&1; then
        box "${color}" "$@"
        return 0
    fi

    ## error and success keep their colour; anything else renders as info
    local gum_color="${color}"
    case "${color}" in
        "${ROLL_BOX_COLOR_ERROR}"|"${ROLL_BOX_COLOR_SUCCESS}") ;;
        *) gum_color="${ROLL_BOX_COLOR_INFO}" ;;
    esac

    printf '%s\n' "$@" | gum style \
        --border rounded \
        --border-foreground "${gum_color}" \
        --foreground "${gum_color}" \
        --padding "0 1" \
        --margin "0" || box "${color}" "$@"

    return 0
}
