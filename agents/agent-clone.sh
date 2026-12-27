#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Gives the agent user its own clone of a repository, and adds a remote to fetch
# from it. Fetching runs as the agent user, so the hooks and config in the clone
# never run as the main user.

AGENT_PROJECTS_DIR="/home/agent/Projects"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-s | --shared] [-r | --remote REMOTE] [-h | --help]
       DIR [NAME]

Clone the repository in DIR for the agent user, so that it can commit without
access to yours. The clone goes in '$AGENT_PROJECTS_DIR/NAME', where NAME is
the name of the repository directory by default. This also adds a remote to your
repository, to fetch the agent's commits.

    -s | --shared               Use the objects in your repository instead of
                                copying them, to save disk space
    -r | --remote REMOTE        Name of the remote to add (default: agent)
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

# Usage: match_opt_v SHORT_OPT LONG_OPT CUR_ARG NXT_ARG VALUE_REF EXTRA_SHIFT_REF
#
# Match an option argument. Options always require a value, which can be
# supplied as the next argument, or appended to the long option with an equals
# sign. SHORT_OPT should take the form '-o' or else be blank. LONG_OPT should
# take the form '--long-option' or else be blank. CUR_ARG is the current
# argument, and must not be blank. NXT_ARG is the next argument, and can be
# blank if there is none. VALUE_REF will be set to the options value on a match.
# EXTRA_SHIFT_REF is used to indicate that an extra argument was consumed for
# the value, and an extra shift should be performed.
function match_opt_v() {
    local short_opt=${1:-@@@@@@@@@@@@@@@@}
    local long_opt=${2:-@@@@@@@@@@@@@@@@}
    local cur_arg=$3
    local nxt_arg=$4
    local value_name=$5
    local -n _value_or_array=${value_name%+}
    local -n _extra_shift=$6
    local tmp_value=""
    _extra_shift=0
    case $cur_arg in
        "$short_opt" | "$long_opt" | "$long_opt="*)
            tmp_value=${cur_arg#"$short_opt"}
            tmp_value=${tmp_value#"$long_opt"}
            tmp_value=${tmp_value#=}
            if [ -z "$tmp_value" ]; then
                if [ -z "$nxt_arg" -o "$nxt_arg" = "--" ]; then
                    err_echo "Missing value for option: $cur_arg"
                    exit 1
                fi
                tmp_value=$nxt_arg
                _extra_shift=1
            fi
            if [ "${value_name: -1:1}" = "+" ]; then
                _value_or_array+=("$tmp_value")
            else
                # shellcheck disable=SC2178
                _value_or_array=$tmp_value
            fi
            return 0;;
    esac
    return 1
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

# Default options
use_shared=0
remote="agent"

# Process all arguments
while [ $# -gt 0 ]; do
    extra_shift=0
    replace_arg=""
    if [ "$1" = "--" ]; then
        shift
        break
    elif [ "${1:0:1}" != "-" ]; then
        # Positional argument
        break
    elif match_opt_b -s --shared "$1" use_shared replace_arg; then :
    elif match_opt_v -r --remote "$1" "${2:-}" remote extra_shift; then :
    elif match_opt_b -h --help "$1" _ replace_arg; then
        show_usage
        exit 0
    else
        # Bad argument
        show_usage
        exit 1
    fi
    [ -n "$replace_arg" ] && shift && set -- "" "$replace_arg" "$@"
    [ $extra_shift -ne 0 ] && shift
    shift
done

if [ $# -lt 1 -o $# -gt 2 ]; then
    show_usage
    exit 1
fi

if [ $(id -u) -eq 0 ]; then
    err_echo "Please run this as the user who owns the repository, not root!"
    exit 1
fi

if ! repo_dir=$(git -C "$1" rev-parse --show-toplevel); then
    err_echo "The directory must be in a Git repository!"
    exit 1
fi

clone_name=${2:-$(basename "$repo_dir")}
case $clone_name in
    .* | -* | */*)
        err_echo "The name cannot have slashes, or start with a dot or a dash!"
        exit 1;;
esac
clone_dir=$AGENT_PROJECTS_DIR/$clone_name

if git -C "$repo_dir" config --get "remote.$remote.url" > /dev/null; then
    err_echo "There is already a remote '$remote', use --remote for another name!"
    exit 1
fi

# The agent user might not have access to the current directory
cd /

if as-agent test -e "$clone_dir"; then
    err_echo "The agent already has '$clone_dir'!"
    exit 1
fi

args_clone=()
if [ $use_shared -ne 0 ]; then
    args_clone=(--shared)
fi
as-agent mkdir -p $AGENT_PROJECTS_DIR
if ! as-agent git clone "${args_clone[@]}" -- "$repo_dir" "$clone_dir" >&2; then
    err_echo "The agent could not clone the repository, check that it can read '$repo_dir'!"
    exit 1
fi

git -C "$repo_dir" remote add "$remote" "$clone_dir"
git -C "$repo_dir" config "remote.$remote.uploadpack" "as-agent -C / git-upload-pack"
git -C "$repo_dir" config "remote.$remote.receivepack" "as-agent -C / git-receive-pack"
git -C "$repo_dir" config "remote.$remote.tagOpt" "--no-tags"

echo "Cloned: $clone_dir" >&2
echo "Added: remote $remote" >&2

exit 0
