#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Sets the address resolution flag on every LE device that has an identity
# resolving key. Without that flag, the kernel leaves the key out of the
# controller's resolving list, but still has the controller filter its
# background scan by identity address. A device that advertises with private
# addresses then never gets through, so it never reconnects on its own.
#
# BlueZ registers the adapter again when it starts, after resuming from
# hibernation, and when the adapter is reset, and the flag is lost each time.
# That can happen a little after this script starts, so it keeps watching for a
# while, and sets the flag again whenever it goes missing. A device paired later
# goes without the flag until one of those happens again.
#
# This never starts BlueZ, so it does nothing if BlueZ was stopped on purpose.

STORAGE_DIR="/var/lib/bluetooth"
SYS_BLUETOOTH_DIR="/sys/class/bluetooth"
ADDRESS_RESOLUTION_FLAG=0x4
WATCH_SECONDS=30
BTMGMT_TIMEOUT=5

# Usage: bluez_property PATH INTERFACE PROPERTY
#
# Prints a string property of a BlueZ object. Fails if BlueZ does not have the
# object, for example an adapter it has not registered yet.
function bluez_property() {
    local reply
    reply=$(busctl --auto-start=no get-property org.bluez "$1" "$2" "$3" 2> /dev/null) || return 1
    reply=${reply#s \"}
    echo "${reply%\"}"
}

# Usage: resolvable_devices ADAPTER
#
# Prints the address and btmgmt address type of every LE device of the adapter
# that has an identity resolving key, one device per line, separated by a tab.
function resolvable_devices() {
    local adapter="$1"
    local adapter_address info address address_type
    adapter_address=$(bluez_property "/org/bluez/$adapter" org.bluez.Adapter1 Address) || return 0
    for info in "$STORAGE_DIR/$adapter_address"/*/info; do
        [ -f "$info" ] || continue
        grep -q '^\[IdentityResolvingKey\]$' "$info" || continue
        address=$(basename "$(dirname "$info")")
        address_type=$(bluez_property "/org/bluez/$adapter/dev_${address//:/_}" \
            org.bluez.Device1 AddressType) || continue
        case "$address_type" in
            "public") printf '%s\t1\n' "$address";;
            "random") printf '%s\t2\n' "$address";;
        esac
    done
}

# Usage: btmgmt_run INDEX ARGS...
#
# Runs btmgmt against one adapter. It must not read from standard input, which
# belongs to the loop over the devices. It gets an empty pipe instead, because it
# hangs if its input is the null device.
function btmgmt_run() {
    local index="$1"
    shift
    : | timeout "$BTMGMT_TIMEOUT" btmgmt --index "$index" "$@"
}

# Usage: set_address_resolution ADAPTER
#
# Sets the flag on every device of the adapter that supports it but is missing
# it, and leaves the other flags alone. Skips devices the kernel does not know.
function set_address_resolution() {
    local adapter="$1"
    local index=${adapter#hci}
    local address address_type output supported current
    while IFS=$'\t' read -r address address_type; do
        output=$(btmgmt_run "$index" get-flags -t "$address_type" "$address" 2> /dev/null) || continue
        supported=$(sed -n 's/^Supported Flags: *//p' <<< "$output")
        current=$(sed -n 's/^Current Flags: *//p' <<< "$output")
        if [ -z "$supported" -o -z "$current" ]; then
            continue
        fi
        if (( !(supported & ADDRESS_RESOLUTION_FLAG) || (current & ADDRESS_RESOLUTION_FLAG) )); then
            continue
        fi
        echo "Setting address resolution on $address of $adapter"
        btmgmt_run "$index" set-flags -f $(( current | ADDRESS_RESOLUTION_FLAG )) \
            -t "$address_type" "$address" > /dev/null || true
    done < <(resolvable_devices "$adapter")
}

for (( second = 0; second < WATCH_SECONDS; second++ )); do
    for adapter_dir in "$SYS_BLUETOOTH_DIR"/hci*; do
        adapter=$(basename "$adapter_dir")
        if [[ "$adapter" =~ ^hci[0-9]+$ ]]; then
            set_address_resolution "$adapter"
        fi
    done
    sleep 1
done

exit 0
