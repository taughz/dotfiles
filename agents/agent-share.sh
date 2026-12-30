#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

AGENT_USER="agent"
PROJECTS_DIR="$HOME/Projects"

# Instructions and skills in the projects directory, which the main user's own
# Claude and Copilot load
PROTECTED_NAMES=("instructions" "skills")

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-r | --revoke] [-h | --help] DIR

Share a project in '$PROJECTS_DIR' with the agent user, by giving it write
access with ACLs. Default ACLs do the same for new files, and let you edit the
files that the agent creates. Files that others cannot read are left alone, and
so are directories that are closed to you. Git directories stay read-only for
the agent, because hooks and Git config run as you.

    -r | --revoke               Remove the agent's write access again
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

# Usage: contains_agents_setup DIR PARENT_DIR
#
# Checks if the directory is in the repository with this script, by looking for
# the sudoers file in it, and in everything above it up to the parent directory.
function contains_agents_setup() {
    local dir=$1
    local parent_dir=$2
    while [ "$dir" != "$parent_dir" -a "$dir" != "/" ]; do
        if [ -e "$dir/agents/as-agent.sudoers.in" ]; then
            return 0
        fi
        dir=$(dirname "$dir")
    done
    return 1
}

# Usage: overlaps DIR OTHER_DIR
#
# Checks if either directory is the same as the other one, or inside it.
function overlaps() {
    local dir=$1
    local other_dir=$2
    case $dir/ in
        "$other_dir"/*) return 0;;
    esac
    case $other_dir/ in
        "$dir"/*) return 0;;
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

# Usage: open_agent_files DIR
#
# Gives the user access to everything in the directory that the agent owns. Some
# tools make private files and directories, which turns off the access that the
# default ACL gives. Only the owner can turn it back on, so this runs as the
# agent.
function open_agent_files() {
    local dir=$1
    local -a args_open=(-user $AGENT_USER ! -type l -exec setfacl -m u:$(id -u):rwX {} +)
    as-agent -C / find $dir -ignore_readdir_race "${args_open[@]}" , \
        -type d ! '(' -readable -executable ')' -prune
}

# Usage: allow_write DIR
#
# Lets the agent write to everything in the directory that the user owns, can
# write, and lets others read, except for Git directories. The default ACL does
# the same for new files, and lets the user edit the files that the agent
# creates.
function allow_write() {
    local dir=$1
    local default_acl; default_acl="u::rwx,u:$AGENT_USER:rwx,u:$(id -u):rwx,g::r-x,o::r-x"
    find_open $dir -name .git -prune -o -user $(id -u) ! -type l -perm -u+w -perm -o+r \
        -exec setfacl -m u:$AGENT_USER:rwX {} +
    find_open $dir -name .git -prune -o -user $(id -u) -type d -perm -o+r \
        -exec setfacl -d -m $default_acl {} +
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

# Default options
revoke=0

# Process all arguments
while [ $# -gt 0 ]; do
    replace_arg=""
    if [ "$1" = "--" ]; then
        shift
        break
    elif [ "${1:0:1}" != "-" ]; then
        # Positional argument
        break
    elif match_opt_b -r --revoke "$1" revoke replace_arg; then :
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
    err_echo "Please run this as the user who owns the project, not root!"
    exit 1
fi

if ! command -v setfacl &> /dev/null; then
    err_echo "The command 'setfacl' must be in PATH!"
    exit 1
fi

if ! id $AGENT_USER &> /dev/null; then
    err_echo "There is no '$AGENT_USER' user, please run 'sudo make install' first!"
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

open_agent_files $project_dir
args_closed=(-type d ! '(' -readable -executable ')' -print -prune)
closed_dirs=$(find $project_dir -ignore_readdir_race "${args_closed[@]}")
if [ -n "$closed_dirs" ]; then
    warn_echo "These directories are closed to you, so they are skipped:"
    printf '%s\n' "$closed_dirs" >&2
fi

if [ $revoke -ne 0 ]; then
    revoke_agent $project_dir
    echo "Revoked: $project_dir" >&2
    agent_files=$(find_open $project_dir -user $AGENT_USER -printf '.')
    if [ -n "$agent_files" ]; then
        warn_echo "The agent owns ${#agent_files} files here, and can still change them!"
        echo "Claim them with 'agent-claim DIR', then run this again" >&2
    fi
    exit 0
fi

case $project_dir/ in
    */.git/*)
        err_echo "Refusing to share a Git directory, because hooks and Git config run as you!"
        exit 1;;
esac

setup_below=$(find_open $project_dir -path '*/agents/as-agent.sudoers.in' -print -quit)
if [ -n "$setup_below" ] || contains_agents_setup $project_dir $projects_dir; then
    err_echo "Refusing to share this repository, because you run its Makefiles as root!"
    exit 1
fi

for protected_name in "${PROTECTED_NAMES[@]}"; do
    protected_dir=$(realpath -m $projects_dir/$protected_name)
    if overlaps $project_dir $protected_dir; then
        err_echo "Refusing to share '$protected_dir', because your own tools load it!"
        exit 1
    fi
done

find_out=$(find_open $project_dir -name .git -prune -print)
git_dirs=()
if [ -n "$find_out" ]; then
    readarray -t git_dirs <<< "$find_out"
fi
for git_dir in "${git_dirs[@]}"; do
    revoke_agent "$git_dir"
done
allow_write $project_dir

echo "Shared: $project_dir" >&2

exit 0
