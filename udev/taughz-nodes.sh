#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Maintains duplicate device nodes for allowed devices in a directory of their
# own, with one subdirectory per kind of device, so that each subdirectory can be
# bind mounted into a container. The container then gets just the devices it
# needs, e.g., the joysticks but not the keyboards and mice. The nodes keep the
# layout of the real nodes, because that is where programs look for them.
#
# This is called from udev. The real device nodes are left alone.

TAUGHZ_DEV_DIR="/dev/taughz"
TAUGHZ_GROUP="plugdev"
TAUGHZ_MODE="0660"
TAUGHZ_PROPERTY="TAUGHZ_DEVICE=1"

# Each kind of device, and the directory of the real device nodes
KIND_DIRS=(
    "input:/dev/input"
    "usb:/dev/bus/usb"
)

UDEV_DATA_DIR="/run/udev/data"
LOCK_FILE="/run/taughz-nodes.lock"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") add NODE MAJOR MINOR
       $(basename "$0") remove NODE

Maintains duplicate device nodes for allowed devices, for use in containers.
EOF
}

# Usage: err_echo ARGS
#
# Same as echo, but for error messages.
function err_echo() {
    echo -n "ERROR: " >&2
    echo "$@" >&2
}

# Usage: node_devnum NODE
#
# Prints the decimal major:minor of a device node. Stat reports those in hex.
function node_devnum() {
    local node=$1
    local major; major=$(stat -c '%t' $node) || return 1
    local minor; minor=$(stat -c '%T' $node) || return 1
    printf '%d:%d\n' "0x$major" "0x$minor"
}

# Usage: mirror_path NODE
#
# Prints the path of the duplicate node for a real device node, e.g., the
# duplicate of '/dev/bus/usb/001/005' is '/dev/taughz/usb/001/005'. Fails if the
# real node is not of any known kind.
function mirror_path() {
    local node=$1
    local kind_dir kind real_dir
    for kind_dir in "${KIND_DIRS[@]}"; do
        kind=${kind_dir%:*}; real_dir=${kind_dir#*:}
        case $node in
            "$real_dir"/*)
                echo "$TAUGHZ_DEV_DIR/$kind/${node#"$real_dir/"}"
                return 0;;
        esac
    done
    return 1
}

# Usage: real_path NODE
#
# Prints the path of the real device node for a duplicate node. This is the
# inverse of mirror_path.
function real_path() {
    local node=$1
    local kind_dir kind real_dir
    for kind_dir in "${KIND_DIRS[@]}"; do
        kind=${kind_dir%:*}; real_dir=${kind_dir#*:}
        case $node in
            "$TAUGHZ_DEV_DIR/$kind"/*)
                echo "$real_dir/${node#"$TAUGHZ_DEV_DIR/$kind/"}"
                return 0;;
        esac
    done
    return 1
}

# Usage: is_plain_path PATH
#
# Checks if any part of the path is a symlink. Make sure there is no funny
# business going on when we write as root.
function is_plain_path() {
    local path=$1
    local resolved; resolved=$(realpath -m $path) || return 1
    if [ "$resolved" != "$path" ]; then
        return 1
    fi
    return 0
}

# Usage: is_allowed NODE
#
# Checks that the real device node for the given duplicate node still exists,
# still has the same device number, and is still allowed. Device numbers are
# reused, so a node left behind by a failed removal could otherwise end up
# pointing at a different device.
function is_allowed() {
    local node=$1
    local real_node; real_node=$(real_path $node) || return 1
    [ -c $node ] || return 1
    [ -c $real_node ] || return 1
    local devnum; devnum=$(node_devnum $node) || return 1
    local real_devnum; real_devnum=$(node_devnum $real_node) || return 1
    [ "$devnum" = "$real_devnum" ] || return 1
    grep -q "^E:$TAUGHZ_PROPERTY\$" $UDEV_DATA_DIR/c$devnum 2> /dev/null
}

# Usage: reconcile
#
# Removes any node that is no longer backed by an allowed device. Removals are
# supposed to take care of that, but a node would otherwise be left behind if
# udev was killed, or if the machine was not shut down cleanly. Directories are
# kept, since removing them could race with another add.
function reconcile() {
    local find_out; find_out=$(find $TAUGHZ_DEV_DIR -mindepth 2 ! -type d)
    local -a nodes=()
    local node
    if [ -n "$find_out" ]; then
        readarray -t nodes <<< "$find_out"
    fi
    for node in "${nodes[@]}"; do
        is_allowed $node || rm -f $node
    done
}

action=${1:-}
node=${2:-}
major=${3:-}
minor=${4:-}

case $action in
    "add") arg_count=4;;
    "remove") arg_count=2;;
    *) show_usage; exit 1;;
esac

if [ $# -ne $arg_count -o -z "$node" ]; then
    show_usage
    exit 1
fi

if [ $action = "add" ]; then
    if ! echo "$major:$minor" | grep -q '^[0-9]\{1,\}:[0-9]\{1,\}$'; then
        err_echo "The major and minor numbers must be integers!"
        exit 1
    fi
fi

if ! mirror=$(mirror_path $node); then
    err_echo "Not a known kind of device node: $node"
    exit 1
fi

# Udev runs events in parallel, and without this, one event could reconcile away
# a node that another event is in the middle of replacing
exec {lock_fd}> $LOCK_FILE
flock $lock_fd

install -d -m 755 $TAUGHZ_DEV_DIR

if ! is_plain_path $mirror; then
    err_echo "Refusing a duplicate node path that contains a link: $mirror"
    exit 1
fi

case $action in
    "add")
        reconcile
        install -d -m 755 $(dirname $mirror)
        rm -f $mirror
        mknod -m $TAUGHZ_MODE $mirror c $major $minor
        if getent group $TAUGHZ_GROUP &> /dev/null; then
            chgrp $TAUGHZ_GROUP $mirror
        fi;;
    "remove")
        rm -f $mirror
        reconcile;;
esac

exit 0
