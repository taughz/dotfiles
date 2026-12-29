#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Creates the agent user, with a group of its own that nobody else is in. The
# main user gives it access to files with ACLs instead, so that no files need to
# change their group.

AGENT_USER="agent"
AGENT_HOME="/home/agent"
AGENT_SHELL="/usr/sbin/nologin"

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

# Usage: deny_scheduler NAME
#
# Keeps the agent user from scheduling jobs with cron or at, which would keep
# running after the agent exits. When there is an allow file, only the users in
# it can schedule jobs, and the deny file is not used.
function deny_scheduler() {
    local name=$1
    local allow_file="/etc/$name.allow"
    local deny_file="/etc/$name.deny"
    if [ -e $allow_file ]; then
        if grep -qx "$AGENT_USER" $allow_file; then
            warn_echo "The user '$AGENT_USER' is in '$allow_file', so it can use $name!"
        fi
        return 0
    fi
    if [ -e $deny_file ] && grep -qx "$AGENT_USER" $deny_file; then
        return 0
    fi
    echo "$AGENT_USER" >> $deny_file
    echo "Denied: $name for user $AGENT_USER" >&2
}

if [ $(id -u) -ne 0 ]; then
    err_echo "Please run this as root, try 'sudo make install'!"
    exit 1
fi

# The main user is whoever ran sudo
main_user=${SUDO_USER:-root}
if [ "$main_user" = "root" ]; then
    err_echo "Please use sudo from your own account, not a root shell!"
    exit 1
fi

if ! command -v setfacl &> /dev/null; then
    err_echo "The command 'setfacl' must be in PATH!"
    exit 1
fi

# The password of a new user is locked
if id $AGENT_USER &> /dev/null; then
    usermod --shell $AGENT_SHELL $AGENT_USER
else
    useradd --system --user-group --create-home --home-dir $AGENT_HOME \
        --shell $AGENT_SHELL $AGENT_USER
    echo "Created: user $AGENT_USER" >&2
fi

# The agent keeps some of its own files private, and those stay private
setfacl -m "u:$main_user:r-x" $AGENT_HOME

deny_scheduler cron
deny_scheduler at

# Git otherwise refuses to use repositories owned by the main user
(cd $AGENT_HOME && runuser -u $AGENT_USER -- env HOME=$AGENT_HOME \
    git config --global --replace-all safe.directory '*')

exit 0
