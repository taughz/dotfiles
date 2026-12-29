#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Shows what the agent user has right now: projects that it can write to, clones,
# and running processes. This looks at the actual access, instead of a list of
# what was shared, so it finds access that was given some other way too.
#
# The agent controls some of the names, so they are quoted before printing.

AGENT_USER="agent"
AGENT_PROJECTS_DIR="/home/agent/Projects"
PROJECTS_DIR="$HOME/Projects"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-h | --help]

Show the projects in '$PROJECTS_DIR' that the agent user can write to, its
clones, and any processes that it is running. This does not change anything.

Clones with nothing left to fetch, and no uncommitted changes, are safe to
remove.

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

# Usage: agent_find DIR FIND_ARG...
#
# Runs find as the agent user, without going into directories that are closed to
# it, since those would be errors.
function agent_find() {
    local dir=$1
    shift
    as-agent -C / find $dir -ignore_readdir_race '(' "$@" ')' , \
        -type d ! '(' -readable -executable ')' -prune
}

# Usage: show_share DIR
#
# Prints a directory that the agent can write to, and warns about Git directories
# in it that are not protected. Git refuses to use the ones that the agent owns.
function show_share() {
    local dir=$1
    local agent_files; agent_files=$(agent_find $dir -user $AGENT_USER -printf '.')
    printf '    %q (%d files owned by the agent)\n' "$dir" ${#agent_files}

    local -a args_git=(-name .git -user $AGENT_USER -prune)
    args_git+=(-o '(' -path '*/.git' -o -path '*/.git/*' ')' ! -type l)
    args_git+=('(' -writable -o -user $AGENT_USER ')' -print -prune)
    local find_out; find_out=$(agent_find $dir "${args_git[@]}")
    if [ -z "$find_out" ]; then
        return 0
    fi
    find_out=$(printf '%s\n' "$find_out" | sed 's#/\.git/.*#/.git#' | LC_ALL=C sort -u)
    local -a git_dirs; readarray -t git_dirs <<< "$find_out"
    local git_dir
    for git_dir in "${git_dirs[@]}"; do
        warn_echo "The agent can change a Git directory: $(printf '%q' "$git_dir")"
    done
    echo "Check the config and hooks, then use 'agent-claim --git' and 'agent-share'" >&2
}

# Usage: show_shares PROJECTS_DIR
#
# Prints everything that the agent can write to. Files that the agent owns, in
# projects that are not shared, are only counted. They count even when they are
# read-only, since the agent can change that.
function show_shares() {
    local projects_dir=$1
    local -a args_find=(! -type l '(' -writable -o -user $AGENT_USER ')')
    args_find+=('(' -type d ! -user $AGENT_USER -printf 'share %p\n' -o -printf 'file %p\n' ')')
    local find_out; find_out=$(agent_find $projects_dir "${args_find[@]}" -prune)
    if [ -z "$find_out" ]; then
        echo "    None"
        return 0
    fi
    local -a entries; readarray -t entries <<< "$find_out"
    local -a files=()
    local entry
    for entry in "${entries[@]}"; do
        case $entry in
            "share "*) show_share "${entry#share }";;
            "file "*) files+=("${entry#file }");;
        esac
    done
    if [ ${#files[@]} -ne 0 ]; then
        warn_echo "The agent owns or can write to ${#files[@]} other files, such as:"
        printf '    %q\n' "${files[@]:0:5}" >&2
        echo "Claim any that it owns with 'agent-claim', then use 'agent-share --revoke'" >&2
    fi
}

# Usage: get_remote REPO_DIR CLONE_DIR REMOTE_REF
#
# Gets the name of the remote for the clone, or blank if there is none.
function get_remote() {
    local repo_dir=$1
    local clone_dir=$2
    local -n _remote=$3
    _remote=""
    local config_out
    config_out=$(git -C "$repo_dir" config --get-regexp '^remote\..*\.url$' 2> /dev/null) \
        || return 0
    local -a lines; readarray -t lines <<< "$config_out"
    local line
    for line in "${lines[@]}"; do
        if [ "${line#* }" = "$clone_dir" ]; then
            _remote=${line%% *}
            _remote=${_remote#remote.}
            _remote=${_remote%.url}
            return 0
        fi
    done
}

# Usage: clone_git CLONE_DIR ARG...
#
# Runs Git as the agent user in the clone, without printing errors.
function clone_git() {
    local clone_dir=$1
    shift
    as-agent -C "$clone_dir" git "$@" 2> /dev/null
}

# Usage: show_clone CLONE_DIR
#
# Prints a clone, the repository that it is from, and any work that would be lost
# by removing it.
function show_clone() {
    local clone_dir=$1
    if ! as-agent -C "$clone_dir" test -e .git; then
        printf '    %q (not a Git repository)\n' "$clone_dir"
        return 0
    fi

    local repo_dir remote
    repo_dir=$(clone_git "$clone_dir" config --get remote.origin.url) || repo_dir=""
    remote=""
    if [ "${repo_dir:0:1}" = "/" ]; then
        get_remote "$repo_dir" "$clone_dir" remote
    fi

    # The clone might not have all of the commits in the repository
    local known=""
    if [ -n "$remote" ]; then
        known=$(git -C "$repo_dir" for-each-ref --format='^%(objectname)')
        printf '    %q (remote %q in %q)\n' "$clone_dir" "$remote" "$repo_dir"
    else
        printf '    %q (no remote for it)\n' "$clone_dir"
    fi

    local -a args_rev=(--count --ignore-missing --all --not --remotes=origin --stdin)
    local new_commits changes
    new_commits=$(printf '%s\n' "$known" | clone_git "$clone_dir" rev-list "${args_rev[@]}") \
        || new_commits=""
    changes=$(clone_git "$clone_dir" status --porcelain) || new_commits=""
    if [ -z "$new_commits" ]; then
        warn_echo "Git failed in this clone, so it might have work that is not fetched!"
        return 0
    fi
    if [ $new_commits -ne 0 ]; then
        echo "        $new_commits commits not fetched"
    fi
    if [ -n "$changes" ]; then
        echo "        Uncommitted changes"
    fi
}

# Usage: show_clones
#
# Prints all of the agent's clones.
function show_clones() {
    local find_out=""
    if as-agent -C / test -d $AGENT_PROJECTS_DIR; then
        find_out=$(as-agent -C / find $AGENT_PROJECTS_DIR -mindepth 1 -maxdepth 1 -type d)
    fi
    if [ -z "$find_out" ]; then
        echo "    None"
        return 0
    fi
    find_out=$(printf '%s\n' "$find_out" | LC_ALL=C sort)
    local -a clone_dirs; readarray -t clone_dirs <<< "$find_out"
    local clone_dir
    for clone_dir in "${clone_dirs[@]}"; do
        show_clone "$clone_dir"
    done
}

# Usage: show_processes
#
# Prints the agent's processes, with how long each has been running.
function show_processes() {
    local ps_out
    ps_out=$(ps -u $AGENT_USER -o pid=,etime=,comm=) || ps_out=""
    if [ -z "$ps_out" ]; then
        echo "    None"
        return 0
    fi
    printf '%s\n' "$ps_out" | sed 's/^/    /'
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

if [ $# -ne 0 ]; then
    show_usage
    exit 1
fi

if [ $(id -u) -eq 0 ]; then
    err_echo "Please run this as the user who owns the projects, not root!"
    exit 1
fi

if ! id $AGENT_USER &> /dev/null; then
    err_echo "There is no '$AGENT_USER' user, please run 'sudo make install' first!"
    exit 1
fi

projects_dir=$(realpath $PROJECTS_DIR)

echo "Shared:"
show_shares $projects_dir
echo "Clones:"
show_clones
echo "Running:"
show_processes

exit 0
