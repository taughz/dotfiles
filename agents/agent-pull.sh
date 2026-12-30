#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Brings the uncommitted changes in the agent's clone into the working tree of
# the current repository. The agent saves its working tree as a commit, without
# moving any of its branches, and only the changes since the last pull are
# applied, as a merge. That way both users can keep editing, and only lines that
# both of them change can conflict. The index is left alone.

# Relative to the top of the clone
AGENT_INDEX=".git/agent-pull-index"
SNAPSHOT_REF="refs/agent-pull/snapshot"
PULLED_REF_PREFIX="refs/agent-pull"

TMP_DIR=$(mktemp -d); readonly TMP_DIR
trap "rm -rf ${TMP_DIR@Q}" EXIT

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-a | --all] [-r | --remote REMOTE] [-h | --help]

Apply the uncommitted changes in the agent's clone, made with 'agent-clone', to
the working tree of the current repository. Only the changes since the last pull
are applied, and they are merged with your own changes, so lines that you both
changed get conflict markers. Commits are not pulled, use 'git fetch' for those.

    -a | --all                  Apply all of the agent's uncommitted changes,
                                not only the ones since the last pull
    -r | --remote REMOTE        Remote for the clone (default: agent)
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

# Usage: take_snapshot REMOTE
#
# Saves the working tree of the clone as a commit on top of its HEAD, as the
# agent, and points the snapshot ref in the clone at it. A separate index keeps
# the agent's own index as it is.
function take_snapshot() {
    local remote=$1
    as-agent -r "$remote" cp .git/index $AGENT_INDEX
    as-agent -r "$remote" env GIT_INDEX_FILE=$AGENT_INDEX git add -A
    local tree; tree=$(as-agent -r "$remote" env GIT_INDEX_FILE=$AGENT_INDEX git write-tree)
    as-agent -r "$remote" rm $AGENT_INDEX
    local commit; commit=$(as-agent -r "$remote" git commit-tree -p HEAD -m "Snapshot" $tree)
    as-agent -r "$remote" git update-ref $SNAPSHOT_REF $commit
}

# Default options
pull_all=0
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
    elif match_opt_b -a --all "$1" pull_all replace_arg; then :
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

if [ $# -ne 0 ]; then
    show_usage
    exit 1
fi

if [ $(id -u) -eq 0 ]; then
    err_echo "Please run this as the user who owns the repository, not root!"
    exit 1
fi

if ! repo_dir=$(git rev-parse --show-toplevel); then
    err_echo "Please run this in a Git repository!"
    exit 1
fi
cd "$repo_dir"

if ! git config --get "remote.$remote.url" > /dev/null; then
    err_echo "There is no clone for the remote '$remote', run 'agent-clone' first!"
    exit 1
fi

take_snapshot "$remote"
git fetch --quiet "$remote" $SNAPSHOT_REF
new_commit=$(git rev-parse --verify 'FETCH_HEAD^{commit}')

pulled_ref="$PULLED_REF_PREFIX/$remote"
old_commit=""
if [ $pull_all -eq 0 ]; then
    old_commit=$(git rev-parse --quiet --verify $pulled_ref) || old_commit=""
fi
if [ -z "$old_commit" ]; then
    old_commit=$(git rev-parse --verify "$new_commit^")
fi

if git diff --quiet $old_commit $new_commit; then
    echo "Nothing to pull" >&2
    git update-ref $pulled_ref $new_commit
    exit 0
fi

git diff --stat $old_commit $new_commit >&2
git diff --binary $old_commit $new_commit > $TMP_DIR/patch

# The merge needs an index that matches the working tree, and this one is thrown
# away afterwards, so your own index stays as it is
index_file=$(git rev-parse --git-path index)
if [ -e "$index_file" ]; then
    cp "$index_file" $TMP_DIR/index
fi
GIT_INDEX_FILE=$TMP_DIR/index git add -A
apply_status=0
GIT_INDEX_FILE=$TMP_DIR/index git apply --3way $TMP_DIR/patch >&2 || apply_status=1
conflicts=$(GIT_INDEX_FILE=$TMP_DIR/index git diff --name-only --diff-filter=U)

if [ $apply_status -ne 0 -a -z "$conflicts" ]; then
    err_echo "The changes could not be applied, so nothing was changed!"
    echo "Restore the files named above, then run this again" >&2
    exit 1
fi

git update-ref $pulled_ref $new_commit
echo "Pulled: $remote" >&2

if [ -n "$conflicts" ]; then
    warn_echo "These files have conflicts:"
    printf '%s\n' "$conflicts" >&2
    exit 1
fi

exit 0
