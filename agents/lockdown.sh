#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Closes the home directory to the agent user, except for the projects directory,
# which it can read. Only the top level is changed, since that blocks access to
# everything below it. Default ACLs do the same for new files, because they take
# the place of the umask.

AGENT_USER="agent"
PROJECTS_DIR="$HOME/Projects"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-n | --dry-run] [-h | --help]

Close everything in '$HOME' to the agent user, except for '$PROJECTS_DIR',
which it can read. New files are covered too, whatever your umask is. The old
mode of each path is printed, so that changes can be undone. Use 'setfacl -k' to
undo a default ACL, and 'setfacl -x u:$AGENT_USER' to undo an ACL.

    -n | --dry-run              Print the changes, but do not make them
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

# Usage: has_acl_support DIR
#
# Checks if the file system of the directory supports ACLs, including default
# ACLs, by setting them on a temporary directory in it.
function has_acl_support() {
    local dir=$1
    local probe_dir; probe_dir=$(mktemp -d -p $dir .lockdown.XXXXXX) || return 1
    local status=0
    setfacl -m u:$AGENT_USER:--x $probe_dir 2> /dev/null || status=1
    setfacl -d -m u::rwx,g::---,o::--- $probe_dir 2> /dev/null || status=1
    rmdir $probe_dir || return 1
    return $status
}

# Usage: change_mode MODE_CHANGE DRY_RUN FIND_ARG...
#
# Applies the mode change to all paths matched by the find arguments, limited to
# paths that the user owns, and that are not symlinks.
function change_mode() {
    local mode_change=$1
    local dry_run=$2
    shift 2
    local find_out; find_out=$(find "$@" -user $(id -u) ! -type l -printf '%m %p\n')
    local -a entries=()
    local entry old_mode path
    if [ -n "$find_out" ]; then
        readarray -t entries <<< "$find_out"
    fi
    for entry in "${entries[@]}"; do
        old_mode=${entry%% *}; path=${entry#* }
        if [ $dry_run -eq 0 ]; then
            chmod $mode_change "$path"
        fi
        printf '%s\n' "Changed mode: $path (was $old_mode, $mode_change)" >&2
    done
}

# Usage: set_acl ACL DRY_RUN PATH
#
# Adds the entries to the ACL of a single path.
function set_acl() {
    local acl=$1
    local dry_run=$2
    local path=$3
    if [ $dry_run -eq 0 ]; then
        setfacl -m $acl $path
    fi
    printf '%s\n' "ACL: $path ($acl)" >&2
}

# Usage: set_default_acl ACL DRY_RUN FIND_ARG...
#
# Sets the default ACL on all directories matched by the find arguments, limited
# to directories that the user owns. The first find argument is the path.
function set_default_acl() {
    local acl=$1
    local dry_run=$2
    shift 2
    if [ $dry_run -eq 0 ]; then
        find "$@" -user $(id -u) -type d -exec setfacl -d -m $acl {} +
    fi
    printf '%s\n' "Default ACL: $1 ($acl)" >&2
}

# Default options
dry_run=0

# Process all arguments
while [ $# -gt 0 ]; do
    replace_arg=""
    if [ "$1" = "--" ]; then
        shift
        break
    elif [ "${1:0:1}" != "-" ]; then
        # Positional argument
        break
    elif match_opt_b -n --dry-run "$1" dry_run replace_arg; then :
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

if [ $# -ne 0 ]; then
    show_usage
    exit 1
fi

if [ $(id -u) -eq 0 ]; then
    err_echo "Please run this as the user who owns the home directory, not root!"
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

# Find does not follow a symlink that it starts from
projects_dir=$(realpath -m $PROJECTS_DIR)

# A failure part of the way through would leave the projects open
acl_dirs=($HOME)
if [ -d $projects_dir ]; then
    acl_dirs+=($projects_dir)
fi
for acl_dir in "${acl_dirs[@]}"; do
    if ! has_acl_support $acl_dir; then
        err_echo "The file system of '$acl_dir' does not support ACLs!"
        exit 1
    fi
done

change_mode go-rwx $dry_run $HOME -mindepth 1 -maxdepth 1 ! -path $PROJECTS_DIR -perm /077
change_mode go-w $dry_run $HOME -maxdepth 0 -perm /022
set_acl u:$AGENT_USER:--x $dry_run $HOME
set_default_acl u::rwx,g::---,o::--- $dry_run $HOME -maxdepth 0

args_others=($HOME -mindepth 1 -maxdepth 1 ! -path $PROJECTS_DIR ! -user $(id -u))
others=$(find "${args_others[@]}" ! -type l -perm /007 -print)
if [ -n "$others" ]; then
    warn_echo "These belong to someone else, so the agent can still access them:"
    printf '%s\n' "$others" >&2
fi

# Write access here would allow replacing a whole project. Nothing below should
# be writable by everyone, since that includes the agent.
if [ -d $projects_dir ]; then
    change_mode go-w $dry_run $projects_dir -maxdepth 0 -perm /022
    set_acl u:$AGENT_USER:r-x $dry_run $projects_dir
    set_default_acl u::rwx,g::r-x,o::r-x $dry_run $projects_dir -maxdepth 0
    change_mode go-rwx $dry_run $projects_dir -mindepth 1 -maxdepth 1 -type f \
        '(' -name '*TOKEN*' -o -name '*PYPIRC*' ')' -perm /077
    change_mode o-w $dry_run $projects_dir -mindepth 1 \
        -type d ! '(' -readable -executable ')' -prune -o -perm -o+w
fi

exit 0
