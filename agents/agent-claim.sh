#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

AGENT_USER="agent"
PROJECTS_DIR="$HOME/Projects"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-g | --git] [-h | --help] DIR

Take ownership of the files that the agent user created in DIR, which must be
inside '$PROJECTS_DIR'. They get your group as well, but the permissions and
ACLs stay the same, so a shared project is still shared. This uses sudo, so it
may ask for your password.

Git directories that the agent owns are skipped. Git refuses to use them as you,
because their hooks and config would run as you.

    -g | --git                  Claim those Git directories too, and remove
                                the agent's write access to them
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

# Usage: warn_echo ARGS
#
# Same as echo, but for warning messages.
function warn_echo() {
    echo -n "WARNING: " >&2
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

# Usage: find_open DIR FIND_ARG...
#
# Runs find, without going into directories that are closed to the user, since
# those would be errors. They can belong to someone else, such as a database
# directory that a container created.
function find_open() {
    local dir=$1
    shift
    find $dir -ignore_readdir_race '(' "$@" ')' , -type d ! '(' -readable -executable ')' -prune
}

# Usage: revoke_agent DIR
#
# Removes the ACL entries that let the agent write to everything in the
# directory that the user owns, and the default ACL entries for new files. A
# failure does not stop it, so it removes as much as it can.
function revoke_agent() {
    local dir=$1
    local default_users; default_users="d:u:$AGENT_USER,d:u:$(id -u)"
    local status=0
    find_open $dir -user $(id -u) ! -type l -exec setfacl -x u:$AGENT_USER {} + || status=1
    find_open $dir -user $(id -u) -type d -exec setfacl -x $default_users {} + || status=1
    return $status
}

# Usage: protect_git_dir DIR
#
# Removes the agent's write access to a Git directory, and write access for
# everyone, which the agent could have given it while it owned the files.
function protect_git_dir() {
    local dir=$1
    local status=0
    revoke_agent $dir || status=1
    find_open $dir -user $(id -u) ! -type l -perm -o+w -exec chmod o-w {} + || status=1
    return $status
}

# Default options
claim_git=0

# Process all arguments
while [ $# -gt 0 ]; do
    replace_arg=""
    if [ "$1" = "--" ]; then
        shift
        break
    elif [ "${1:0:1}" != "-" ]; then
        # Positional argument
        break
    elif match_opt_b -g --git "$1" claim_git replace_arg; then :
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
    err_echo "Please run this as the user who will own the files, not root!"
    exit 1
fi

if [ $claim_git -ne 0 ] && ! command -v setfacl &> /dev/null; then
    err_echo "The command 'setfacl' must be in PATH!"
    exit 1
fi

if [ ! -d "$1" ]; then
    err_echo "The project must be a directory!"
    exit 1
fi

projects_dir=$(realpath $PROJECTS_DIR)
project_dir=$(realpath "$1")
case $project_dir in
    "$projects_dir"/*) :;;
    *)
        err_echo "The project must be inside '$PROJECTS_DIR'!"
        exit 1;;
esac

args_skip=()
if [ $claim_git -eq 0 ]; then
    args_agent_git=(-name .git -user $AGENT_USER -prune)
    args_skip=("${args_agent_git[@]}" -o)
    skipped=$(sudo find $project_dir -ignore_readdir_race "${args_agent_git[@]}" -print)
    if [ -n "$skipped" ]; then
        warn_echo "Skipped Git directories that the agent owns:"
        printf '%s\n' "$skipped" >&2
        echo "Check their config and hooks first, then claim them with --git" >&2
    fi
fi

# The agent can change the project while this runs, so this only takes files that
# the agent owns, and never follows symlinks, even in the middle of a path. The
# group changes too, or the agent could still write to files with group write.
args_find=($project_dir -ignore_readdir_race "${args_skip[@]}" -user $AGENT_USER -printf '.')
args_find+=(-execdir chown --no-dereference --from=$AGENT_USER $(id -u):$(id -g) {} +)
claim_status=0
claimed=$(sudo find "${args_find[@]}" | wc -c) || claim_status=1

echo "Claimed: $project_dir ($claimed files)" >&2

# The claimed files keep their permissions and ACLs, which would still let the
# agent edit hooks and config that now run as the main user. This runs even when
# the claim failed, since it may have claimed some of them.
if [ $claim_git -ne 0 ]; then
    find_out=$(sudo find $project_dir -ignore_readdir_race -name .git -prune -print)
    git_dirs=()
    if [ -n "$find_out" ]; then
        readarray -t git_dirs <<< "$find_out"
    fi
    for git_dir in "${git_dirs[@]}"; do
        protect_git_dir "$git_dir" || claim_status=1
    done
fi

if [ $claim_status -ne 0 ]; then
    err_echo "Some files could not be changed, please run this again!"
    exit 1
fi

exit 0
