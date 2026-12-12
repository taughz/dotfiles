#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Maintains duplicate device nodes for joysticks in a directory of their own, so
# that the directory can be bind mounted into a container. The container then
# gets just the joysticks it needs, but not the keyboards and mice.
#
# This is called from udev. The real device nodes are left alone.

JOYSTICK_DIR="/dev/input/joysticks"
JOYSTICK_GROUP="plugdev"
JOYSTICK_MODE="0660"

UDEV_DATA_DIR="/run/udev/data"
SYS_INPUT_DIR="/sys/class/input"

# Usage: node_devnum NODE
#
# Prints the decimal major:minor of a device node. Stat reports those in hex.
function node_devnum() {
    local node="$1"
    local major minor
    major=$(stat -c '%t' "$node")
    minor=$(stat -c '%T' "$node")
    printf '%d:%d\n' "0x$major" "0x$minor"
}

# Usage: is_joystick NAME
#
# Checks that the input device of the given name still exists, still has the
# device number of the node we made for it, and is still a joystick. Input
# device numbers are reused, so a node left behind by a failed removal could
# otherwise end up pointing at a keyboard.
function is_joystick() {
    local name="$1"
    local node="$JOYSTICK_DIR/$name"
    local devnum
    [ -c "$node" ] || return 1
    [ -r "$SYS_INPUT_DIR/$name/dev" ] || return 1
    devnum=$(node_devnum "$node")
    [ "$devnum" = "$(cat "$SYS_INPUT_DIR/$name/dev")" ] || return 1
    grep -q "^E:ID_INPUT_JOYSTICK=" "$UDEV_DATA_DIR/c$devnum" 2> /dev/null
}

# Usage: reconcile
#
# Removes any node that is no longer backed by a joystick. Removals are supposed
# to take care of that, but a node would otherwise be left behind if udev was
# killed, or if the machine was not shut down cleanly.
function reconcile() {
    local node name
    for node in "$JOYSTICK_DIR"/*; do
        [ -e "$node" ] || continue
        name=$(basename "$node")
        is_joystick "$name" || rm -f "$node"
    done
}

action=${1:-}
name=${2:-}

if [ -z "$action" -o -z "$name" ]; then
    echo "ERROR: Usage: $(basename "$0") add NAME MAJOR MINOR | remove NAME" >&2
    exit 1
fi

install -d -m 755 "$JOYSTICK_DIR"

case "$action" in
    "add")
        major=${3:-}
        minor=${4:-}
        if [ -z "$major" -o -z "$minor" ]; then
            echo "ERROR: Adding a node requires a major and minor number!" >&2
            exit 1
        fi
        reconcile
        rm -f "$JOYSTICK_DIR/$name"
        mknod -m "$JOYSTICK_MODE" "$JOYSTICK_DIR/$name" c "$major" "$minor"
        if getent group "$JOYSTICK_GROUP" &> /dev/null; then
            chgrp "$JOYSTICK_GROUP" "$JOYSTICK_DIR/$name"
        fi;;
    "remove")
        rm -f "$JOYSTICK_DIR/$name"
        reconcile;;
    *)
        echo "ERROR: Unknown action: $action" >&2
        exit 1;;
esac

exit 0
