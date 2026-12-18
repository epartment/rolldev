#!/usr/bin/env bash
[[ ! ${ROLL_DIR} ]] && >&2 echo -e "\033[31mThis script is not intended to be run directly!\033[0m" && exit 1

## Command Registry System
## Discovers and manages commands across all Roll directories
## Compatible with Bash 3.2+ (macOS default)

# Command registry cache using indexed arrays for Bash 3.2 compatibility
ROLL_REGISTRY_COMMANDS=()
ROLL_REGISTRY_PATHS=()
ROLL_REGISTRY_HELP_PATHS=()
ROLL_REGISTRY_SOURCES=()
ROLL_REGISTRY_CATEGORIES=()
ROLL_REGISTRY_DESCRIPTIONS=()
ROLL_REGISTRY_PRIORITIES=()
ROLL_REGISTRY_INITIALIZED=0

# Real category/description metadata is parsed from `.help` file headers (see
# extractCommandMetadata below) and is only ever loaded on demand by loadRegistryMetadata - never
# during initializeRegistry, which runs on every `roll` dispatch. This flag tracks whether that
# lazy pass has happened yet for the current registry snapshot.
ROLL_REGISTRY_METADATA_LOADED=0

# Search-path tiers; a lower number wins when two directories provide the same command name.
ROLL_REGISTRY_TIER_PROJECT=1
ROLL_REGISTRY_TIER_USER=2
ROLL_REGISTRY_TIER_RECLU=3
ROLL_REGISTRY_TIER_BUILTIN=4

# `<tier>:<directory>` entries, filled by resolveCommandSearchPaths
ROLL_ENV_COMMAND_PATHS=()
ROLL_GLOBAL_COMMAND_PATHS=()

## Collect the command directories to scan. ROLL_ENV_COMMAND_PATHS holds the project-local and
## environment-type directories that exist, ROLL_GLOBAL_COMMAND_PATHS the user, RECLU and built-in
## directories whether or not they exist. The environment-type directories need ROLL_ENV_TYPE, so
## this runs when the registry is built rather than when this file is sourced.
function resolveCommandSearchPaths() {
    ROLL_ENV_COMMAND_PATHS=()
    ROLL_GLOBAL_COMMAND_PATHS=(
        "${ROLL_REGISTRY_TIER_USER}:${ROLL_HOME_DIR}/commands"
        "${ROLL_REGISTRY_TIER_RECLU}:${ROLL_HOME_DIR}/reclu"
        "${ROLL_REGISTRY_TIER_BUILTIN}:${ROLL_DIR}/commands"
    )

    if [[ -n "${ROLL_ENV_PATH}" && -d "${ROLL_ENV_PATH}/.roll/commands" ]]; then
        ROLL_ENV_COMMAND_PATHS+=("${ROLL_REGISTRY_TIER_PROJECT}:${ROLL_ENV_PATH}/.roll/commands")
    fi

    if [[ -n "${ROLL_ENV_TYPE}" ]]; then
        local dir
        for dir in "${ROLL_HOME_DIR}/commands/${ROLL_ENV_TYPE}" "${ROLL_HOME_DIR}/reclu/${ROLL_ENV_TYPE}"; do
            if [[ -d "${dir}" ]]; then
                ROLL_ENV_COMMAND_PATHS+=("${ROLL_REGISTRY_TIER_PROJECT}:${dir}")
            fi
        done
        if [[ -d "${ROLL_DIR}/commands/${ROLL_ENV_TYPE}" ]]; then
            ROLL_ENV_COMMAND_PATHS+=("${ROLL_REGISTRY_TIER_USER}:${ROLL_DIR}/commands/${ROLL_ENV_TYPE}")
        fi
    fi
}

## findCommandIndex <command>
## Sets ROLL_REGISTRY_INDEX to the command's position in the registry, or -1. Returns its answer in a
## variable rather than on stdout, because it runs once for every .cmd file on every dispatch.
function findCommandIndex() {
    local command="$1" i=0
    ROLL_REGISTRY_INDEX=-1
    while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
        if [[ "${ROLL_REGISTRY_COMMANDS[$i]}" == "$command" ]]; then
            ROLL_REGISTRY_INDEX=$i
            return 0
        fi
        i=$((i + 1))
    done
}

## Read the `## @description:` / `## @category:` header a `.help` file may carry in its first 5
## lines and echo the requested field. One grep per file (see readCommandMetadataHeader below,
## which this delegates to), and only ever called from loadRegistryMetadata - never from
## registerCommand/scanCommandDirectory, so it does not run during normal command dispatch.
## A missing file or missing header degrades gracefully: empty description, "general" category -
## RECLU's `.help` files predate this convention and are expected to hit that fallback.
function extractCommandMetadata() {
    local help_file="$1"
    local metadata_type="$2"

    readCommandMetadataHeader "$help_file"

    case "$metadata_type" in
        description)
            echo "$ROLL_METADATA_DESCRIPTION"
            ;;
        category)
            echo "$ROLL_METADATA_CATEGORY"
            ;;
        *)
            echo ""
            ;;
    esac
}

## Parse both metadata fields from a help file in a single grep pass, setting
## ROLL_METADATA_DESCRIPTION and ROLL_METADATA_CATEGORY (category defaults to "general").
function readCommandMetadataHeader() {
    local help_file="$1"
    local header line

    ROLL_METADATA_DESCRIPTION=""
    ROLL_METADATA_CATEGORY="general"

    [[ -f "$help_file" ]] || return 0

    ## `|| true` is required: grep exits 1 on no match, and under bin/roll set -e a
    ## VAR=$(cmd) assignment is NOT exempt the way a plain command in an && list is - it would
    ## kill the whole CLI for every .help file that has no header (e.g. all of RECLU own files).
    header="$(head -n 5 "$help_file" | grep -E '^## @(description|category):')" || true
    [[ -z "$header" ]] && return 0

    while IFS= read -r line; do
        case "$line" in
            '## @description:'*)
                ROLL_METADATA_DESCRIPTION="${line#'## @description:'}"
                ROLL_METADATA_DESCRIPTION="${ROLL_METADATA_DESCRIPTION# }"
                ;;
            '## @category:'*)
                ROLL_METADATA_CATEGORY="${line#'## @category:'}"
                ROLL_METADATA_CATEGORY="${ROLL_METADATA_CATEGORY# }"
                [[ -z "$ROLL_METADATA_CATEGORY" ]] && ROLL_METADATA_CATEGORY="general"
                ;;
        esac
    done <<< "$header"

    ## Explicit return 0: without it the function's exit status is whatever the last read-loop
    ## iteration left behind, which under bash 3.2 can be the (exempted-in-place-but-still-
    ## propagated) status of the `[[ -z ]] &&` guard above. That nonzero status then kills the
    ## whole CLI at the bare top-level call site in loadRegistryMetadata, since a plain command is
    ## not exempt from set -e the way a command inside a while/&&/|| list is.
    return 0
}

## Populate real category/description metadata for every registered command from its `.help`
## file. Lazy and memoized via ROLL_REGISTRY_METADATA_LOADED: call this from the registry
## sub-commands that actually display metadata (list --format json, categories, search, stats,
## info, export). Never call it from initializeRegistry/scanCommandDirectory - that path runs on
## every `roll` invocation and must stay grep-free to keep startup cost flat.
function loadRegistryMetadata() {
    initializeRegistry

    [[ $ROLL_REGISTRY_METADATA_LOADED -eq 1 ]] && return 0

    local i=0
    while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
        readCommandMetadataHeader "${ROLL_REGISTRY_HELP_PATHS[$i]}"
        ROLL_REGISTRY_DESCRIPTIONS[$i]="$ROLL_METADATA_DESCRIPTION"
        ROLL_REGISTRY_CATEGORIES[$i]="$ROLL_METADATA_CATEGORY"
        i=$((i + 1))
    done

    ROLL_REGISTRY_METADATA_LOADED=1
}

## Register a single command in the registry. "source" is the search-path tier the command was
## found under (environment/global) - not the real category, which is loaded lazily later.
function registerCommand() {
    local command="$1"
    local cmd_path="$2"
    local help_path="$3"
    local priority="$4"
    local source="${5:-global}"

    findCommandIndex "$command"
    local existing_index=$ROLL_REGISTRY_INDEX

    if [[ $existing_index -ge 0 ]]; then
        # Command already exists, check priority
        local existing_priority="${ROLL_REGISTRY_PRIORITIES[$existing_index]}"
        if [[ $priority -lt $existing_priority ]]; then
            # New command has higher priority, replace it
            ROLL_REGISTRY_PATHS[$existing_index]="$cmd_path"
            ROLL_REGISTRY_HELP_PATHS[$existing_index]="$help_path"
            ROLL_REGISTRY_PRIORITIES[$existing_index]="$priority"
            ROLL_REGISTRY_SOURCES[$existing_index]="$source"
            ROLL_REGISTRY_CATEGORIES[$existing_index]=""
            ROLL_REGISTRY_DESCRIPTIONS[$existing_index]=""
        fi
    else
        # New command, add to registry
        ROLL_REGISTRY_COMMANDS+=("$command")
        ROLL_REGISTRY_PATHS+=("$cmd_path")
        ROLL_REGISTRY_HELP_PATHS+=("$help_path")
        ROLL_REGISTRY_PRIORITIES+=("$priority")
        ROLL_REGISTRY_SOURCES+=("$source")
        ROLL_REGISTRY_CATEGORIES+=("")
        ROLL_REGISTRY_DESCRIPTIONS+=("")
    fi
}

## Scan a directory for commands
function scanCommandDirectory() {
    local search_entry="$1"
    local priority="${search_entry%%:*}"
    local directory="${search_entry#*:}"
    local source="${2:-global}"

    # Skip if directory doesn't exist
    if [[ ! -d "$directory" ]]; then
        return 0
    fi

    local cmd_file help_file command_name

    # Find all .cmd files in directory
    for cmd_file in "$directory"/*.cmd; do
        # Skip if no .cmd files found (glob didn't match)
        [[ ! -f "$cmd_file" ]] && continue

        command_name="${cmd_file##*/}"
        command_name="${command_name%.cmd}"
        help_file="$directory/$command_name.help"

        registerCommand "$command_name" "$cmd_file" "$help_file" "$priority" "$source"
    done
}

## Initialize command registry by scanning all directories
function initializeRegistry() {
    # Skip if already initialized
    if [[ $ROLL_REGISTRY_INITIALIZED -eq 1 ]]; then
        return 0
    fi
    
    # Clear existing registry
    ROLL_REGISTRY_COMMANDS=()
    ROLL_REGISTRY_PATHS=()
    ROLL_REGISTRY_HELP_PATHS=()
    ROLL_REGISTRY_SOURCES=()
    ROLL_REGISTRY_CATEGORIES=()
    ROLL_REGISTRY_DESCRIPTIONS=()
    ROLL_REGISTRY_PRIORITIES=()
    ROLL_REGISTRY_METADATA_LOADED=0

    resolveCommandSearchPaths

    # Environment-specific directories first: they hold the highest-priority tiers
    local search_path
    for search_path in "${ROLL_ENV_COMMAND_PATHS[@]}"; do
        scanCommandDirectory "$search_path" "environment"
    done
    for search_path in "${ROLL_GLOBAL_COMMAND_PATHS[@]}"; do
        scanCommandDirectory "$search_path" "global"
    done
    
    ROLL_REGISTRY_INITIALIZED=1
}

## Get command information from registry
function getCommandInfo() {
    local command="$1"
    local info_type="$2"
    
    findCommandIndex "$command"
    local index=$ROLL_REGISTRY_INDEX
    [[ $index -eq -1 ]] && return 1
    
    case "$info_type" in
        path)
            echo "${ROLL_REGISTRY_PATHS[$index]}"
            ;;
        help)
            echo "${ROLL_REGISTRY_HELP_PATHS[$index]}"
            ;;
        source)
            echo "${ROLL_REGISTRY_SOURCES[$index]}"
            ;;
        category)
            loadRegistryMetadata
            echo "${ROLL_REGISTRY_CATEGORIES[$index]}"
            ;;
        description)
            loadRegistryMetadata
            echo "${ROLL_REGISTRY_DESCRIPTIONS[$index]}"
            ;;
        priority)
            echo "${ROLL_REGISTRY_PRIORITIES[$index]}"
            ;;
        *)
            return 1
            ;;
    esac
}

## Check if command exists in registry
function isCommandRegistered() {
    findCommandIndex "$1"
    [[ $ROLL_REGISTRY_INDEX -ge 0 ]]
}

## List all registered commands
function listRegisteredCommands() {
    local filter="${1:-}"
    local category_filter="${2:-}"

    [[ -n "$category_filter" ]] && loadRegistryMetadata

    local i=0
    while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
        local command="${ROLL_REGISTRY_COMMANDS[$i]}"
        local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
        
        # Apply filters
        if [[ -n "$filter" && ! "$command" =~ $filter ]]; then
            i=$((i + 1))
            continue
        fi
        
        if [[ -n "$category_filter" && "$category" != "$category_filter" ]]; then
            i=$((i + 1))
            continue
        fi
        
        echo "$command"
        i=$((i + 1))
    done
}

## List commands by category
function listCommandsByCategory() {
    local target_category="${1:-}"

    loadRegistryMetadata

    # Get unique categories if no specific category requested
    if [[ -z "$target_category" ]]; then
        local categories=()
        local i=0
        while [[ $i -lt ${#ROLL_REGISTRY_CATEGORIES[@]} ]]; do
            local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
            local found=0
            local existing_category
            for existing_category in "${categories[@]}"; do
                if [[ "$existing_category" == "$category" ]]; then
                    found=1
                    break
                fi
            done
            [[ $found -eq 0 ]] && categories+=("$category")
            i=$((i + 1))
        done
        
        # Display all categories
        for category in "${categories[@]}"; do
            echo -e "\033[33m$(capitalize "$category") Commands:\033[0m"
            listCommandsByCategory "$category"
            echo ""
        done
        return 0
    fi
    
    # List commands in specific category
    local i=0
    while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
        local command="${ROLL_REGISTRY_COMMANDS[$i]}"
        local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
        local description="${ROLL_REGISTRY_DESCRIPTIONS[$i]}"
        
        if [[ "$category" == "$target_category" ]]; then
            printf "  %-20s %s\n" "$command" "$description"
        fi
        i=$((i + 1))
    done
}

## findCommand <name>
## Builds the registry if needed and sets ROLL_CMD_EXEC and ROLL_CMD_HELP to the command's script and
## help file; returns 1 when no command has that name. Call it in the current shell, not in $(...),
## so the registry it builds stays available to the command that runs next.
function findCommand() {
    initializeRegistry

    findCommandIndex "$1"
    if [[ $ROLL_REGISTRY_INDEX -lt 0 ]]; then
        return 1
    fi

    ROLL_CMD_EXEC="${ROLL_REGISTRY_PATHS[$ROLL_REGISTRY_INDEX]}"
    ROLL_CMD_HELP="${ROLL_REGISTRY_HELP_PATHS[$ROLL_REGISTRY_INDEX]}"
    return 0
}

## Refresh registry (useful after adding new commands)
function refreshRegistry() {
    ROLL_REGISTRY_INITIALIZED=0
    initializeRegistry
}

## Display registry statistics
function showRegistryStats() {
    initializeRegistry
    loadRegistryMetadata

    echo -e "\033[33mCommand Registry Statistics:\033[0m"
    echo "  Total commands: ${#ROLL_REGISTRY_COMMANDS[@]}"
    
    # Count by category
    local categories=()
    local category_counts=()
    local i=0
    
    while [[ $i -lt ${#ROLL_REGISTRY_CATEGORIES[@]} ]]; do
        local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
        local found_index=-1
        local j=0
        
        # Find existing category
        for existing_category in "${categories[@]}"; do
            if [[ "$existing_category" == "$category" ]]; then
                found_index=$j
                break
            fi
            j=$((j + 1))
        done
        
        if [[ $found_index -ge 0 ]]; then
            # Increment existing category count
            category_counts[$found_index]=$((${category_counts[$found_index]} + 1))
        else
            # Add new category
            categories+=("$category")
            category_counts+=(1)
        fi
        
        i=$((i + 1))
    done
    
    # Display category counts
    i=0
    while [[ $i -lt ${#categories[@]} ]]; do
        printf "  %-15s: %d commands\n" "$(capitalize "${categories[$i]}")" "${category_counts[$i]}"
        i=$((i + 1))
    done
}

## Print one `<tier>:<directory>` search path, marked by whether the directory exists.
function printCommandSearchPath() {
    local priority="${1%%:*}"
    local directory="${1#*:}"
    local mark="❌"
    [[ -d "$directory" ]] && mark="✅"
    echo "  ${mark} Priority $priority: $directory"
}

## Display command search paths
function showRegistryPaths() {
    resolveCommandSearchPaths

    echo "Command Search Paths (by priority):"
    echo ""
    
    # Show environment-specific paths first
    local search_path
    if [[ ${#ROLL_ENV_COMMAND_PATHS[@]} -gt 0 ]]; then
        echo "Environment-Specific Paths (${ROLL_ENV_TYPE:-unknown}):"
        for search_path in "${ROLL_ENV_COMMAND_PATHS[@]}"; do
            printCommandSearchPath "$search_path"
        done
        echo ""
    fi
    
    # Show global command paths
    echo "Global Command Paths:"
    for search_path in "${ROLL_GLOBAL_COMMAND_PATHS[@]}"; do
        printCommandSearchPath "$search_path"
    done
}

## Export command list for external tools
function exportCommands() {
    local format="${1:-simple}"

    initializeRegistry

    case "$format" in
        json)
            loadRegistryMetadata
            echo "["
            local i=0
            while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
                local command="${ROLL_REGISTRY_COMMANDS[$i]}"
                local path="${ROLL_REGISTRY_PATHS[$i]}"
                local help_path="${ROLL_REGISTRY_HELP_PATHS[$i]}"
                local source="${ROLL_REGISTRY_SOURCES[$i]}"
                local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
                local description="${ROLL_REGISTRY_DESCRIPTIONS[$i]}"
                local priority="${ROLL_REGISTRY_PRIORITIES[$i]}"

                echo "  {"
                echo "    \"command\": \"$(jsonEscape "$command")\","
                echo "    \"path\": \"$(jsonEscape "$path")\","
                echo "    \"help_path\": \"$(jsonEscape "$help_path")\","
                echo "    \"source\": \"$(jsonEscape "$source")\","
                echo "    \"category\": \"$(jsonEscape "$category")\","
                echo "    \"description\": \"$(jsonEscape "$description")\","
                echo "    \"priority\": $priority"
                if [[ $i -eq $((${#ROLL_REGISTRY_COMMANDS[@]} - 1)) ]]; then
                    echo "  }"
                else
                    echo "  },"
                fi
                i=$((i + 1))
            done
            echo "]"
            ;;
        csv)
            loadRegistryMetadata
            echo "command,path,help_path,source,category,description,priority"
            local i=0
            while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
                local command="${ROLL_REGISTRY_COMMANDS[$i]}"
                local path="${ROLL_REGISTRY_PATHS[$i]}"
                local help_path="${ROLL_REGISTRY_HELP_PATHS[$i]}"
                local source="${ROLL_REGISTRY_SOURCES[$i]}"
                local category="${ROLL_REGISTRY_CATEGORIES[$i]}"
                local description="${ROLL_REGISTRY_DESCRIPTIONS[$i]}"
                local priority="${ROLL_REGISTRY_PRIORITIES[$i]}"

                echo "$command,$path,$help_path,$source,$category,\"$description\",$priority"
                i=$((i + 1))
            done
            ;;
        simple|*)
            local i=0
            while [[ $i -lt ${#ROLL_REGISTRY_COMMANDS[@]} ]]; do
                echo "${ROLL_REGISTRY_COMMANDS[$i]}"
                i=$((i + 1))
            done
            ;;
    esac
} 