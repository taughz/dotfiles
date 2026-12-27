#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Runs a command as the agent user, such as Claude or Copilot. This script runs
# twice: first as the main user, to switch users with sudo, and then as the agent
# user, to set up the environment.

AGENT_USER="agent"
AGENT_PROJECTS_DIR="/home/agent/Projects"
AS_AGENT="/usr/local/bin/as-agent"
TOOLS_BIN_DIR="/usr/local/lib/as-agent/bin"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-C | --directory DIR] [-c | --clone]
       [-r | --remote REMOTE] [-h | --help] [COMMAND [ARG...]]

Run COMMAND as the '$AGENT_USER' user in the current directory, or start a shell
if there is no command. For example, 'as-agent claude' or 'as-agent copilot'.

Claude and Copilot run without asking for permission when started this way.

    -C | --directory DIR        Run in DIR instead of the current directory
    -c | --clone                Run in the agent's clone of the current
                                repository, made with 'agent-clone'
    -r | --remote REMOTE        Same as --clone, but for the clone with this
                                remote (default: agent)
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
run_dir=""
use_clone=0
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
    elif match_opt_v -C --directory "$1" "${2:-}" run_dir extra_shift; then :
    elif match_opt_b -c --clone "$1" use_clone replace_arg; then :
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

if [ $use_clone -ne 0 -o -n "$remote" ]; then
    remote=${remote:-agent}
    clone_dir=$(git config --get "remote.$remote.url") || clone_dir=""
    case $clone_dir in
        "$AGENT_PROJECTS_DIR"/*) :;;
        *)
            err_echo "There is no clone for the remote '$remote', run 'agent-clone' first!"
            exit 1;;
    esac
    run_dir=$clone_dir
fi

# The agent user changes to the directory by its full path. If it only inherited
# the current directory, then it could use one inside of a closed directory.
current_user=$(id -un)
if [ "$current_user" != "$AGENT_USER" ]; then
    current_dir=$(pwd -P)
    case $run_dir in
        "") run_dir=$current_dir;;
        /*) :;;
        *) run_dir=$current_dir/$run_dir;;
    esac
    exec sudo --set-home --user $AGENT_USER -- $AS_AGENT --directory "$run_dir" -- "$@"
fi

if [ -n "$run_dir" ] && ! cd "$run_dir" 2> /dev/null; then
    err_echo "The user '$AGENT_USER' cannot access '$run_dir'!"
    exit 1
fi

if [ ! -r . -o ! -x . ]; then
    err_echo "The user '$AGENT_USER' cannot access the current directory!"
    exit 1
fi

export PATH="$TOOLS_BIN_DIR:$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"

# The login shell refuses to run anything, so tools need to be given a real one
export SHELL="/bin/bash"

# The tools are pinned, and owned by root
export DISABLE_AUTOUPDATER=1
export COPILOT_AUTO_UPDATE="false"

# Access to the display would allow sending input to the main user's windows
unset DISPLAY XAUTHORITY WAYLAND_DISPLAY

# Without a session bus, tools start their own, along with a keyring that cannot
# be unlocked. Neither ever exits, so more are left behind on every run.
export DBUS_SESSION_BUS_ADDRESS="disabled:"

if [ $# -eq 0 ]; then
    set -- $SHELL
fi

git_name="Agent"
git_email="agent@localhost"

# The user account is what limits the tools, so they do not need to ask first.
# These go before the other arguments, so that those can override them.
case $1 in
    "claude")
        git_name="Claude"
        git_email="noreply@anthropic.com"
        shift
        set -- claude --permission-mode bypassPermissions "$@";;
    "copilot")
        git_name="Copilot"
        git_email="198982749+Copilot@users.noreply.github.com"
        shift
        set -- copilot --yolo "$@";;
esac

# A project can have the main user's name in its Git config, and the environment
# takes priority over that
export GIT_AUTHOR_NAME=$git_name
export GIT_AUTHOR_EMAIL=$git_email
export GIT_COMMITTER_NAME=$git_name
export GIT_COMMITTER_EMAIL=$git_email

exec "$@"
