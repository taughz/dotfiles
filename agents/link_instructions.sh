#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Links the user's rules and skills for Claude and Copilot to the shared copies
# in the projects directory. Both the main user and the agent user can run this,
# so that they use the same files. The main user's own tools load them, so the
# agent user refuses to link anything that it could change.

AGENT_USER="agent"

# Each shared directory of rules, relative to the projects directory, and the
# directory for the links to them, relative to the home directory. Each rule has
# its own link, because Copilot does not follow a link to a directory of rules.
RULE_DIRS=(
    "agent_config/rules/shared:.claude/rules/shared"
    "agent_config/rules/claude:.claude/rules/claude"
    "agent_config/rules/shared:.copilot/instructions/shared"
    "agent_config/rules/copilot:.copilot/instructions/copilot"
)
# Each shared skill, and the link to it, relative to the same directories
SKILL_LINKS=(
    "agent_config/skills/taughz-og-shell-style:.claude/skills/taughz-og-shell-style"
    "agent_config/skills/taughz-og-shell-style:.copilot/skills/taughz-og-shell-style"
    "agent_config/skills/taughz-shell-style:.claude/skills/taughz-shell-style"
    "agent_config/skills/taughz-shell-style:.copilot/skills/taughz-shell-style"
    "agent_config/skills/core-worktrees:.copilot/skills/core-worktrees"
    "agent_config/skills/bazel-agent-config:.copilot/skills/bazel-agent-config"
)

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-h | --help] PROJECTS_DIR

Link your rules and skills for Claude and Copilot to the copies in PROJECTS_DIR.
Existing links are replaced, but existing files and directories are not.

    -h | --help                 Display this help message
EOF
}

# Usage: err_echo ARGS
#
# Same as echo, but for error messages.
function err_echo() {
    echo -n "ERROR: " >&2
    echo "$@" >&2
}

# Usage: match_opt_b SHORT_OPT LONG_OPT CUR_ARG VALUE_REF REPLACE_ARG_REF
#
# Match an boolean option argument. SHORT_OPT should take the form '-o' or else
# be blank. LONG_OPT should take the form '--long-option' or else be blank.
# CUR_ARG is the current argument, and must not be blank. VALUE_REF will be set
# to '1' on a match. REPLACE_ARG_REF is used to indicate that multiple short
# boolean options have been chained together, e.g., '-abc' and the current
# argument should be replaced via set.
function match_opt_b() {
    local short_opt=${1:-@@@@@@@@@@@@@@@@}
    local long_opt=${2:-@@@@@@@@@@@@@@@@}
    local cur_arg=$3
    local prefix=${cur_arg:0:1}
    local -n _value=$4
    local -n _replace_arg=$5
    _replace_arg=""
    case $cur_arg in
        "$short_opt" | "$long_opt")
            _value=1
            return 0;;
        "$short_opt"*)
            _value=1
            _replace_arg=$prefix${cur_arg#"$short_opt"}
            return 0;;
    esac
    return 1
}

# Usage: can_link SOURCE LINK
#
# Checks that the source is readable, and that making the link would not lose
# anything.
function can_link() {
    local source=$1
    local link=$2
    if [ ! -r "$source" ]; then
        err_echo "Missing or not readable: $source"
        return 1
    fi
    if [ -L "$link" -o ! -e "$link" ]; then
        return 0
    fi
    if [ ! -f "$link" ] || ! cmp -s "$source" "$link"; then
        err_echo "Not the same as the shared copy, please merge it first: $link"
        return 1
    fi
    return 0
}

# Usage: is_writable SOURCE PROJECTS_DIR
#
# Checks if the current user can change the source, anything in it, or any
# directory above it, up to and including the projects directory. Anything that
# cannot be checked counts as writable.
function is_writable() {
    local source=$1
    local projects_dir=$2
    local find_out dir
    find_out=$(find "$source" -writable -print -quit) || return 0
    if [ -n "$find_out" ]; then
        return 0
    fi
    dir=$(dirname "$source")
    while [ "$dir" != "/" ]; do
        if [ -w "$dir" ]; then
            return 0
        fi
        if [ "$dir" = "$projects_dir" ]; then
            break
        fi
        dir=$(dirname "$dir")
    done
    return 1
}

# Process all arguments
while [ $# -gt 0 ]; do
    replace_arg=""
    if [ "$1" = "--" ]; then
        shift
        break
    elif [ "${1:0:1}" != "-" ]; then
        # Positional argument
        break
    elif match_opt_b -h --help "$1" _ replace_arg; then
        show_usage
        exit 0
    else
        # Bad argument
        show_usage
        exit 1
    fi
    [ -n "$replace_arg" ] && shift && set -- "" "$replace_arg" "$@"
    shift
done

if [ $# -ne 1 ]; then
    show_usage
    exit 1
fi

if [ $(id -u) -eq 0 ]; then
    err_echo "Please run this as the user who needs the links, not root!"
    exit 1
fi

if [ ! -d "$1" ]; then
    err_echo "The projects directory must exist!"
    exit 1
fi
projects_dir=$(realpath "$1")

links=("${SKILL_LINKS[@]}")
for rule_ent in "${RULE_DIRS[@]}"; do
    rule_dir=${rule_ent%%:*}; link_dir=${rule_ent#*:}
    for rule in "$projects_dir/$rule_dir"/*.instructions.md; do
        rule_name=$(basename "$rule")
        links+=("$rule_dir/$rule_name:$link_dir/$rule_name")
    done
done

current_user=$(id -un)

# Check everything first, so a problem does not leave only some of the links
all_ok=1
for link_ent in "${links[@]}"; do
    source=$projects_dir/${link_ent%%:*}; link=$HOME/${link_ent#*:}
    if ! can_link "$source" "$link"; then
        all_ok=0
    elif [ "$current_user" = "$AGENT_USER" ] && is_writable "$source" $projects_dir; then
        err_echo "The agent can edit this, but your own tools load it: $source"
        all_ok=0
    fi
done
if [ $all_ok -eq 0 ]; then
    exit 1
fi

for link_ent in "${links[@]}"; do
    source=$projects_dir/${link_ent%%:*}; link=$HOME/${link_ent#*:}
    mkdir -p "$(dirname "$link")"
    ln -sfn "$source" "$link"
    echo "Linked: $link" >&2
done

exit 0
