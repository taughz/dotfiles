#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Brings the uncommitted changes from one side of an agent clone into the
# working tree of the other side. Run by the main user, it pulls the agent's
# changes from the clone. Run by the agent in its clone, it pulls the main
# user's changes. Each side's working tree is saved as a commit, without moving
# any branches, and only the changes since the last sync are applied, as a
# merge. The index is left alone.
#
# Both directions share two baselines, kept in the clone, because the agent
# cannot write to the main user's repository. Each baseline is the tree of one
# side that the other side already has. After a pull, the receiving side's
# baseline gets the pulled changes merged in, so the next pull the other way
# does not send them back.

AGENT_USER="agent"
AGENT_PROJECTS_DIR="/home/agent/Projects"

# Relative to the top of the clone
AGENT_INDEX=".git/agent-sync-index"
SNAPSHOT_REF="refs/agent-sync/snapshot"
AGENT_BASE_REF="refs/agent-sync/agent-base"
USER_BASE_REF="refs/agent-sync/user-base"

TMP_DIR=$(mktemp -d); readonly TMP_DIR
trap "rm -rf ${TMP_DIR@Q}" EXIT

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-a | --all] [-r | --remote REMOTE] [-h | --help]

Apply the uncommitted changes from the other side of a clone, made with
'agent-clone', to your working tree. Run it in your repository to get the
agent's changes, and the agent runs it in its clone to get yours. Only the
changes since the last sync are applied, and they are merged with your own
changes, so lines that you both changed get conflict markers. Neither side gets
back the changes that it sent. Commits are not pulled, use 'git fetch' for
those.

    -a | --all                  Apply all of the other side's uncommitted
                                changes, not only the ones since the last sync
    -r | --remote REMOTE        Remote for the clone (default: agent), only in
                                your repository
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

# Usage: clone_git ARGS
#
# Runs Git in the clone, as the agent. Anything that this prints comes from the
# agent, so the main user must check it before using it in their repository.
function clone_git() {
    if [ $is_agent -ne 0 ]; then
        git "$@"
    else
        as-agent -r "$remote" git "$@"
    fi
}

# Usage: read_ref REF
#
# Prints the commit that REF points to in the clone, or nothing if there is
# none.
function read_ref() {
    local ref=$1
    clone_git rev-parse --quiet --verify "$ref^{commit}" || true
}

# Usage: fetch_user_head
#
# Fetches the main user's HEAD into the clone, and prints its commit. The
# clone's origin is the main user's repository.
function fetch_user_head() {
    clone_git fetch --quiet origin HEAD
    clone_git rev-parse --verify 'FETCH_HEAD^{commit}'
}

# Usage: take_agent_snapshot
#
# Saves the working tree of the clone as a commit on top of its HEAD, as the
# agent, and points the snapshot ref in the clone at it. A separate index keeps
# the agent's own index as it is.
function take_agent_snapshot() {
    as-agent -r "$remote" cp .git/index $AGENT_INDEX
    as-agent -r "$remote" env GIT_INDEX_FILE=$AGENT_INDEX git add -A
    local tree; tree=$(as-agent -r "$remote" env GIT_INDEX_FILE=$AGENT_INDEX git write-tree)
    as-agent -r "$remote" rm $AGENT_INDEX
    local commit; commit=$(clone_git commit-tree -p HEAD -m "Snapshot" $tree)
    clone_git update-ref $SNAPSHOT_REF $commit
}

# Usage: take_user_snapshot USER_DIR SEED
#
# Saves the main user's working tree in USER_DIR as a commit in the clone, as
# the agent, and prints the commit. Nothing is written to their repository. The
# index starts from SEED, so files that are tracked but ignored stay tracked.
# The main user's own excludes take the place of the agent's.
function take_user_snapshot() {
    local user_dir=$1
    local seed=$2
    local index=$TMP_DIR/user-index
    local git_dir; git_dir=$(git rev-parse --absolute-git-dir)
    local exclude_file=$user_dir/.git/info/exclude
    if [ ! -f "$exclude_file" ]; then
        exclude_file="/dev/null"
    fi
    local -a args_git=(-C "$user_dir" --git-dir=$git_dir "--work-tree=$user_dir")
    args_git+=(-c "core.excludesFile=$exclude_file")
    GIT_INDEX_FILE=$index git read-tree $seed
    if ! GIT_INDEX_FILE=$index git "${args_git[@]}" add -A; then
        err_echo "The agent cannot read all of the files in '$user_dir'!"
        exit 1
    fi
    local tree; tree=$(GIT_INDEX_FILE=$index git write-tree)
    git commit-tree -m "Snapshot" $tree
}

# Usage: merge_baseline BASE OURS THEIRS
#
# Merges the changes from BASE to THEIRS into OURS in the clone, and prints the
# result as a commit. Conflicts take the version in THEIRS, which is what the
# other side sent.
function merge_baseline() {
    local base=$1
    local ours=$2
    local theirs=$3
    local -a args_merge=(--write-tree --name-only --no-messages -X theirs --merge-base=$base)
    local merge_status=0
    local merge_out; merge_out=$(clone_git merge-tree "${args_merge[@]}" $ours $theirs) \
        || merge_status=$?
    if [ $merge_status -gt 1 ]; then
        err_echo "The baseline could not be updated, so nothing was changed!"
        exit 1
    fi
    local tree; tree=$(printf '%s\n' "$merge_out" | sed -n 1p)
    clone_git commit-tree -m "Baseline" $tree
}

# Default options
pull_all=0
remote=""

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
current_user=$(id -un)

if ! repo_dir=$(git rev-parse --show-toplevel); then
    err_echo "Please run this in a Git repository!"
    exit 1
fi
cd "$repo_dir"

is_agent=0
if [ "$current_user" = "$AGENT_USER" ]; then
    is_agent=1
fi

if [ $is_agent -ne 0 ]; then
    if [ -n "$remote" ]; then
        err_echo "The agent cannot use a remote, run this in the clone instead!"
        exit 1
    fi
    case $repo_dir in
        "$AGENT_PROJECTS_DIR"/*) :;;
        *)
            err_echo "The agent can only run this in a clone in '$AGENT_PROJECTS_DIR'!"
            exit 1;;
    esac
    user_dir=$(git config --get remote.origin.url) || user_dir=""
    case $user_dir in
        /*) :;;
        *) user_dir="";;
    esac
    if [ -z "$user_dir" -o ! -d "$user_dir" ]; then
        err_echo "The origin of this clone is not a local directory, run 'agent-clone' first!"
        exit 1
    fi
    user_name=$(stat -c %U "$user_dir")
else
    remote=${remote:-agent}
    if ! git config --get "remote.$remote.url" > /dev/null; then
        err_echo "There is no clone for the remote '$remote', run 'agent-clone' first!"
        exit 1
    fi
fi

# Every commit used in the main user's repository comes from their own Git, so
# the agent cannot slip in anything else
if [ $is_agent -ne 0 ]; then
    source_ref=$USER_BASE_REF
    dest_ref=$AGENT_BASE_REF
    old_commit=""
    if [ $pull_all -eq 0 ]; then
        old_commit=$(read_ref $USER_BASE_REF)
    fi
    if [ -z "$old_commit" ]; then
        old_commit=$(fetch_user_head)
    fi
    new_commit=$(take_user_snapshot "$user_dir" $old_commit)
    dest_base=$(read_ref $AGENT_BASE_REF)
    if [ -z "$dest_base" ]; then
        dest_base=$(git rev-parse --verify 'HEAD^{commit}')
    fi
else
    source_ref=$AGENT_BASE_REF
    dest_ref=$USER_BASE_REF
    take_agent_snapshot
    git fetch --quiet "$remote" $SNAPSHOT_REF
    new_commit=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
    saved_base=$(read_ref $AGENT_BASE_REF)
    old_commit=""
    if [ $pull_all -eq 0 -a -n "$saved_base" ]; then
        git fetch --quiet "$remote" $AGENT_BASE_REF
        old_commit=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
    fi
    if [ -z "$old_commit" ]; then
        old_commit=$(git rev-parse --verify "$new_commit^")
    fi
    dest_base=$(read_ref $USER_BASE_REF)
    if [ -z "$dest_base" ]; then
        dest_base=$(fetch_user_head)
    fi
fi

if git diff --quiet $old_commit $new_commit; then
    echo "Nothing to pull" >&2
    clone_git update-ref $source_ref $new_commit
    exit 0
fi

new_dest_base=$(merge_baseline $old_commit $dest_base $new_commit)

if [ $is_agent -eq 0 ]; then
    git diff --stat $old_commit $new_commit >&2
fi
git diff --binary $old_commit $new_commit > $TMP_DIR/patch

# The merge needs an index that matches the working tree, and this one is thrown
# away afterwards, so your own index stays as it is
index_file=$(git rev-parse --git-path index)
if [ -e "$index_file" ]; then
    cp "$index_file" $TMP_DIR/index
fi
GIT_INDEX_FILE=$TMP_DIR/index git add -A
cp $TMP_DIR/index $TMP_DIR/index-before
before_tree=$(GIT_INDEX_FILE=$TMP_DIR/index-before git write-tree)
apply_status=0
GIT_INDEX_FILE=$TMP_DIR/index git apply --3way $TMP_DIR/patch > $TMP_DIR/apply-out 2>&1 \
    || apply_status=1
grep -vxF "Falling back to direct application..." $TMP_DIR/apply-out >&2 || true
conflicts=$(GIT_INDEX_FILE=$TMP_DIR/index git diff --name-only --diff-filter=U)

if [ $apply_status -ne 0 -a -z "$conflicts" ]; then
    err_echo "The changes could not be applied, so nothing was changed!"
    echo "Restore the files named above, then run this again" >&2
    exit 1
fi

printf 'update %s %s\nupdate %s %s\n' $source_ref $new_commit $dest_ref $new_dest_base \
    | clone_git update-ref --stdin

# The agent sees only what changed in its own working tree, so changes that it
# already had do not show up as new
if [ $is_agent -ne 0 ]; then
    cp $TMP_DIR/index-before $TMP_DIR/index-after
    GIT_INDEX_FILE=$TMP_DIR/index-after git add -A
    after_tree=$(GIT_INDEX_FILE=$TMP_DIR/index-after git write-tree)
    if git diff --quiet $before_tree $after_tree; then
        echo "Pulled the changes that $user_name made in $user_dir, but you already had them"
    else
        echo "Pulled these changes that $user_name made in $user_dir:"
        echo
        git diff --stat $before_tree $after_tree
        echo
        git diff $before_tree $after_tree
    fi
else
    echo "Pulled: $remote" >&2
fi

if [ -n "$conflicts" ]; then
    warn_echo "These files have conflicts:"
    printf '%s\n' "$conflicts" >&2
    exit 1
fi

exit 0
