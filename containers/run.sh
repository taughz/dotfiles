#!/bin/bash

# Copyright (c) 2023 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# The image to launch
IMAGE_REPO="ghcr.io/taughz/dev"
DEFAULT_TARGET_TAG="main"

# The default projects directory
DEFAULT_PROJECTS_DIR="$HOME/Projects"

# The host runtime directory
RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/user/$(id -u)}

# The host directory holding the container files, and its subdirectories
TAUGHZ_DIR="$HOME/.taughz"
TAUGHZ_VOLS_DIR="$TAUGHZ_DIR/vols"
TAUGHZ_XAUTH_DIR="$TAUGHZ_DIR/xauth"

# The host GnuPG directory and the directory of the restricted agent socket
GNUPG_DIR=${GNUPGHOME:-$HOME/.gnupg}
GNUPG_EXTRA_DIR="$RUNTIME_DIR/gnupg-extra"

# The host password store, but the container only gets the container subtree
PASS_DIR=${PASSWORD_STORE_DIR:-$HOME/.password-store}
PASS_CONTAINER_DIR="$PASS_DIR/container"

# The host PulseAudio directory and its socket
PULSE_DIR="$RUNTIME_DIR/pulse"
PULSE_SOCKET="$PULSE_DIR/native"

# The host Avahi directory and its socket
AVAHI_DIR="/run/avahi-daemon"
AVAHI_SOCKET="$AVAHI_DIR/socket"

# The host directory of device nodes allowed into the container, by kind
TAUGHZ_DEV_DIR="/dev/taughz"

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-t | --tag TAG] [-p | --projects [DIR]] [-z | --tz]
            [-P | --privileged] [-D | --devices] [-h | --help]

Run the Taughz development container.

    -t | --tag TAG          Run the container with the given tag
    -p | --projects [DIR]   Bind mount projects directory
    -z | --tz               Use the host timezone
    -P | --privileged       Run the container in privileged mode
    -D | --devices          Bind mount all host devices
    -h | --help             Display this help message
EOF
}

# Usage: get_from_env ENV VAR
#
# Get a variable from an environment, as produced by printenv or similar. The
# variables are expected to have the format 'VAR=VALUE'.
function get_from_env() {
    local env="$1"
    local var="$2"
    echo "$env" | grep "^$var=" | cut -d = -f 2
}

# Usage: ensure_exists [f|d] MODE PATH
#
# Ensure that a file or directory exists. If it does not exist, create the file
# or directory with the given permissions.
function ensure_exists() {
    local fod="$1"
    local mode="$2"
    local path="$3"
    if [ -e "$path" ]; then
        return 0
    fi
    case "$fod" in
        "f" | "file") install -m "$mode" /dev/null "$path";;
        "d" | "dir") install -d -m "$mode" "$path";;
        *) echo "ERROR: ensure_exists must specify 'f' or 'd'" >&2; return 1;;
    esac
}

# Usage: echo_cmd COMMAND [ARGS...]
#
# Prints the command, then runs it. The parts of the command that would be
# interpreted by the shell are quoted.
function echo_cmd() {
    local arg
    local line=""
    for arg in "$@"; do
        if printf '%s' "$arg" | grep -qzE '^[A-Za-z0-9_@%+=:,./-]+$'; then
            line+=" $arg"
        else
            line+=" ${arg@Q}"
        fi
    done
    printf '%s\n' "Running command:$line" >&2
    "$@"
}

# Usage: check_gpg_config
#
# Checks that the host can forward GPG into the container. The container never
# gets private keys, only the public keyring and the restricted agent socket.
function check_gpg_config() {
    local socket="$GNUPG_EXTRA_DIR/S.gpg-agent"
    if [ ! -S "$socket" ]; then
        echo "ERROR: No restricted GPG agent socket: $socket" >&2
        echo "ERROR: Did you install the extra socket config file?" >&2
        return 1
    fi
    if ! gpg-connect-agent -S "$socket" NOP /bye 2> /dev/null | grep -q '^OK'; then
        echo "ERROR: The restricted GPG agent socket is not responding: $socket" >&2
        return 1
    fi
    # Creates the public keyring and trust database if they don't exist
    if ! gpg --batch --no-auto-check-trustdb --list-keys &> /dev/null; then
        echo "ERROR: Failed to read the GPG public keyring in: $GNUPG_DIR" >&2
        return 1
    fi
    # Check for specific GPG files we will mount
    local file
    for file in pubring.kbx trustdb.gpg; do
        if [ ! -f "$GNUPG_DIR/$file" ]; then
            echo "ERROR: No GPG file: $GNUPG_DIR/$file" >&2
            return 1
        fi
    done
}

# Usage: make_xauth_file DEST
#
# Writes the host X11 cookie for the current display to the destination file,
# with the family changed to wildcard. Normally, cookies are tied to the
# hostname, but a wildcard cookie works whatever the container hostname is.
function make_xauth_file() {
    local dest="$1"
    local host_xauthority=${XAUTHORITY:-$HOME/.Xauthority}
    if ! command -v xauth &> /dev/null; then
        echo "WARNING: No xauth on the host!" >&2
        return 1
    fi
    if [ ! -f $host_xauthority ]; then
        echo "WARNING: No X11 authority file: $host_xauthority" >&2
        return 1
    fi
    local cookies
    cookies=$(xauth -q -f $host_xauthority nlist $DISPLAY | sed -e 's/^..../ffff/' || true)
    if [ -z "$cookies" ]; then
        echo "WARNING: No readable X11 cookie for display $DISPLAY in: $host_xauthority" >&2
        return 1
    fi
    if ! printf '%s\n' "$cookies" | xauth -q -f "$dest" nmerge -; then
        echo "WARNING: Failed to write the X11 cookie to: $dest" >&2
        return 1
    fi
}

# Usage: add_group_flags GROUP FLAGS_REF
#
# Adds flags for the given GROUP to FLAGS_REF. The flags assume the use of
# environment variables named `FIXED_<GROUP>_GID`, which are used later in the
# entry point. If the group does not exist, this function does nothing.
function add_group_flags() {
    local group="$1"
    local -n _flags=$2
    local gid
    gid=$(getent group $group | cut -d : -f 3 | head -n 1 || true)
    if [ ${gid:-0} -eq 0 ]; then
        return 0
    fi
    _flags+=(--group-add "$gid")
    if [ $fixed_user -ne 0 ]; then
        _flags+=(--env "FIXED_${group^^}_GID=$gid")
    fi
}

# Default options
target_tag=$DEFAULT_TARGET_TAG
mount_projects=0
projects_dir=$DEFAULT_PROJECTS_DIR
use_tz=0
privileged=0
mount_devices=0

# Convert long options to short options, preserving order
for arg in "$@"; do
    case "$arg" in
        "--tag") set -- "$@" "-t";;
        "--projects") set -- "$@" "-p";;
        "--tz") set -- "$@" "-z";;
        "--privileged") set -- "$@" "-P";;
        "--devices") set -- "$@" "-D";;
        "--help") set -- "$@" "-h";;
        *) set -- "$@" "$arg";;
    esac
    shift
done

# Parse short options using getopts
while getopts "t:pzPDh" arg &> /dev/null; do
    case "$arg" in
        "t") target_tag=$OPTARG;;
        "p")
            mount_projects=1
            [ $OPTIND -le $# ] && next_opt=${!OPTIND} || next_opt="-"
            if ! printf "%s\n" "$next_opt" | grep -q "^-"; then
                projects_dir=$next_opt
                OPTIND=$((OPTIND + 1))
            fi;;
        "z") use_tz=1;;
        "P") privileged=1;;
        "D") mount_devices=1;;
        "h") show_usage; exit 0;;
        "?") show_usage; exit 1;;
    esac
done

# Shift positional arguments into place
shift $((OPTIND - 1))

# There are no positional arguments
if [ $# -gt 0 ]; then
    show_usage
    exit 1
fi

# Determine the target image
TARGET_IMAGE="$IMAGE_REPO:$target_tag"

# Check projects directory
if [ $mount_projects -ne 0 -a ! -d "$projects_dir" ]; then
    echo "ERROR: Projects directory must exist: $projects_dir" >&2
    exit 1
fi

# Check privileged mode for the devices
if [ $mount_devices -ne 0 -a $privileged -eq 0 ]; then
    echo "ERROR: Mounting the host devices requires privileged mode!" >&2
    exit 1
fi

# Check for Docker
if ! command -v docker &> /dev/null; then
    echo "ERROR: Docker is required!" >&2
    exit 1
fi

# Check for GnuPG
if ! command -v gpg &> /dev/null || ! command -v gpg-connect-agent &> /dev/null; then
    echo "ERROR: GnuPG is required!" >&2
    exit 1
fi

# Check for fatal GPG configuration issues
if ! check_gpg_config; then
    exit 1
fi

# The variables from inside the container
IMAGE_ENV=$(docker run --rm --entrypoint printenv $TARGET_IMAGE)
DEV_USER=$(get_from_env "$IMAGE_ENV" "DEV_USER")
DEV_USER_UID=$(get_from_env "$IMAGE_ENV" "DEV_USER_UID")
DEV_USER_HOME=$(get_from_env "$IMAGE_ENV" "DEV_USER_HOME")

# Ensure the files and directories we expect exist
ensure_exists f 644 $HOME/.bazelrc
ensure_exists d 700 $HOME/.cache/bazel-shared
ensure_exists d 700 $HOME/.cache/bazel-shared/disk
ensure_exists d 700 $HOME/.cache/bazel-shared/repo
ensure_exists d 700 $HOME/.cache/bazel-taughz
ensure_exists d 700 $HOME/.cache/pip
ensure_exists d 700 $HOME/.cache/uv
ensure_exists d 700 $HOME/.claude
ensure_exists f 600 $HOME/.claude.json
ensure_exists d 700 $HOME/.config/gcloud
ensure_exists d 700 $HOME/.config/gh
ensure_exists f 600 $HOME/.config/gh/config.yml
ensure_exists d 700 $HOME/.copilot
ensure_exists f 644 $HOME/.gitconfig
ensure_exists d 700 $HOME/.jfrog
ensure_exists d 700 $HOME/.ssh
ensure_exists d 700 $HOME/.xpra
ensure_exists d 700 $PASS_DIR
ensure_exists d 700 $PASS_CONTAINER_DIR
ensure_exists d 700 $TAUGHZ_DIR
ensure_exists d 700 $TAUGHZ_VOLS_DIR
ensure_exists d 700 $TAUGHZ_XAUTH_DIR

# Get the user data ready
passwd_ent=$(getent passwd $(id -u))
user_name=$(echo $passwd_ent | cut -d : -f 1)
user_uid=$(echo $passwd_ent | cut -d : -f 3)
user_gid=$(echo $passwd_ent | cut -d : -f 4)
user_fullname=$(echo $passwd_ent | cut -d : -f 5 | cut -d , -f 1)

# Determine if we need to fix the user at runtime
fixed_user=$([ $user_name != $DEV_USER -o $user_uid -ne $DEV_USER_UID ] && echo 1 || echo 0)

fixed_user_flags=()
if [ $fixed_user -ne 0 ]; then
    echo "Detected user mismatch, user will be fixed at runtime" >&2
    fixed_user_flags+=(--user root)
    fixed_user_flags+=(--env "FIXED_DEV_USER=$user_name")
    fixed_user_flags+=(--env "FIXED_DEV_USER_UID=$user_uid")
    fixed_user_flags+=(--env "FIXED_DEV_USER_GID=$user_gid")
    fixed_user_flags+=(--env "FIXED_DEV_USER_FULLNAME=$user_fullname")
fi

# The home directory inside the container
CHOME=$([ $fixed_user -eq 0 ] && echo $DEV_USER_HOME || echo "/home/$user_name")

# The container cookie is per launch, and removed when the container exits
xauth_file=""
trap '[ -z "$xauth_file" ] || rm -f $xauth_file' EXIT

display_flags=()
if [ -z "${DISPLAY:-}" ]; then
    echo "WARNING: DISPLAY is not set, X11 will not be available!" >&2
else
    display_flags+=(--env "DISPLAY=$DISPLAY")
    # Local displays need their socket, but TCP displays do not. Only the one
    # socket is shared, because X servers in the container cannot see the host
    # lock files, and could replace the sockets of other host displays.
    if printf '%s\n' $DISPLAY | grep -qE '^(unix)?:'; then
        display_num=$(printf '%s\n' $DISPLAY | sed -E 's/^(unix)?:([0-9]+).*$/\2/')
        x11_socket="/tmp/.X11-unix/X$display_num"
        if [ -S $x11_socket ]; then
            display_flags+=(--mount "type=bind,src=$x11_socket,dst=$x11_socket,readonly")
        else
            echo "WARNING: No X11 socket: $x11_socket" >&2
            echo "WARNING: X11 will rely on the abstract socket!" >&2
        fi
    fi
    # Generate an X11 cookie for the current display
    xauth_file=$(mktemp -p $TAUGHZ_XAUTH_DIR Xauthority.XXXXXX)
    if make_xauth_file $xauth_file; then
        display_flags+=(--mount "type=bind,src=$xauth_file,dst=$CHOME/.host/Xauthority,readonly")
    else
        echo "WARNING: X11 will rely on xhost access!" >&2
    fi
fi

audio_flags=()
if [ -S $PULSE_SOCKET ]; then
    audio_flags+=(--mount "type=bind,src=$PULSE_DIR,dst=/run/user/$user_uid/pulse,readonly")
else
    echo "WARNING: No PulseAudio socket: $PULSE_SOCKET" >&2
    echo "WARNING: Sound will not be available!" >&2
fi

mdns_flags=()
if [ -S $AVAHI_SOCKET ]; then
    mdns_flags+=(--mount "type=bind,src=$AVAHI_DIR,dst=/run/avahi-daemon,readonly")
else
    echo "WARNING: No Avahi socket: $AVAHI_SOCKET" >&2
    echo "WARNING: mDNS names will not resolve!" >&2
fi


SSH_FLAGS=(
    --mount "type=bind,src=$HOME/.ssh,dst=$CHOME/.ssh"
)

GPG_FLAGS=(
    # Only the restricted agent socket and the public keyring, never private keys.
    # The container copies the public keyring into place, so its own is writable.
    --mount "type=bind,src=$GNUPG_EXTRA_DIR,dst=/run/user/$user_uid/gnupg,readonly"
    --mount "type=bind,src=$GNUPG_DIR/pubring.kbx,dst=$CHOME/.host/gnupg/pubring.kbx,readonly"
    --mount "type=bind,src=$GNUPG_DIR/trustdb.gpg,dst=$CHOME/.host/gnupg/trustdb.gpg,readonly"
)

PASS_FLAGS=(
    # Only the container subtree, as the container's whole password store
    --mount "type=bind,src=$PASS_CONTAINER_DIR,dst=$CHOME/.password-store,readonly"
)

GIT_FLAGS=(
    --mount "type=bind,src=$HOME/.gitconfig,dst=$CHOME/.gitconfig"
)

GH_FLAGS=(
    # Only mount the config, credentials will be in the password store
    --mount "type=bind,src=$HOME/.config/gh/config.yml,dst=$CHOME/.config/gh/config.yml"
)

XPRA_FLAGS=(
    --mount "type=bind,src=$HOME/.xpra,dst=$CHOME/.xpra"
)

CLAUDE_FLAGS=(
    --mount "type=bind,src=$HOME/.claude.json,dst=$CHOME/.claude.json"
    --mount "type=bind,src=$HOME/.claude,dst=$CHOME/.claude"
)

COPILOT_FLAGS=(
    --mount "type=bind,src=$HOME/.copilot,dst=$CHOME/.copilot"
)

BAZEL_FLAGS=(
    # Keep the output separate, but share the disk and repository caches
    --mount "type=bind,src=$HOME/.bazelrc,dst=$CHOME/.bazelrc"
    --mount "type=bind,src=$HOME/.cache/bazel-taughz,dst=$CHOME/.cache/bazel"
    --mount "type=bind,src=$HOME/.cache/bazel-shared,dst=$CHOME/.cache/bazel-shared"
)

PIP_FLAGS=(
    --mount "type=bind,src=$HOME/.cache/pip,dst=$CHOME/.cache/pip"
)

UV_FLAGS=(
    --mount "type=bind,src=$HOME/.cache/uv,dst=$CHOME/.cache/uv"
)

JFROG_FLAGS=(
    --mount "type=bind,src=$HOME/.jfrog,dst=$CHOME/.jfrog"
)

GCLOUD_FLAGS=(
    --mount "type=bind,src=$HOME/.config/gcloud,dst=$CHOME/.config/gcloud"
)

# Host directories are discovered automatically from the environment variables,
# and are always readonly (it's assumed scripts may be shared)
host_flags=()
for host_ent in $(printf '%s\n' "$IMAGE_ENV" | grep '^HOST_[A-Z0-9_]*_\(DIR\|FILE\)=.' | sort); do
    host_dst=${host_ent#*=}
    case ${host_ent%%=*} in
        *_DIR) host_fod=d; host_mode=700;;
        *_FILE) host_fod=f; host_mode=600;;
    esac
    host_src=$TAUGHZ_DIR/$(basename $host_dst)
    ensure_exists $host_fod $host_mode $host_src
    host_flags+=(--mount "type=bind,src=$host_src,dst=$host_dst,readonly")
done

# Volumes are discovered automatically from the environment variables, and are
# always writable by the container, thus used for persistence
vol_flags=()
for vol_ent in $(printf '%s\n' "$IMAGE_ENV" | grep '^VOL_[A-Z0-9_]*_DIR=.' | sort); do
    vol_dst=${vol_ent#*=}
    vol_src=$TAUGHZ_VOLS_DIR/$(basename $vol_dst)
    ensure_exists d 700 $vol_src
    vol_flags+=(--mount "type=bind,src=$vol_src,dst=$vol_dst")
done

projects_flags=()
if [ $mount_projects -ne 0 ]; then
    projects_basename=$(basename "$projects_dir")
    projects_flags+=(--mount "type=bind,src=$projects_dir,dst=$CHOME/$projects_basename")
fi

tz_flags=()
if [ $use_tz -ne 0 ]; then
    tz_flags+=(--mount "type=bind,src=/etc/timezone,dst=/etc/timezone")
    tz_flags+=(--mount "type=bind,src=/etc/localtime,dst=/etc/localtime")
fi

privileged_flags=()
if [ $privileged -ne 0 ]; then
    echo "WARNING: Running a privileged container!" >&2
    privileged_flags+=(--privileged)
else
    privileged_flags+=(--cap-add SYS_PTRACE) # For debugging
fi

gpu_flags=()
if [ -d /dev/dri ]; then
    gpu_flags+=(--device /dev/dri)
    add_group_flags video gpu_flags
    add_group_flags render gpu_flags
fi

# If necessary, use the NVIDIA Container Toolkit to injects the driver into the container
if [ -e /proc/driver/nvidia/version ]; then
    if command -v nvidia-container-runtime-hook &> /dev/null; then
        gpu_flags+=(--gpus all)
        gpu_flags+=(--env "NVIDIA_DRIVER_CAPABILITIES=all")
    else
        echo "WARNING: NVIDIA GPU detected, but the NVIDIA Container Toolkit is missing!" >&2
    fi
fi

# By default, mount the allowed subset of devices, assuming that's been
# configured on the host. When running privileged, the special devices flag must
# be given to mount all devices, otherwise even privileged containers get the
# subset of devices. Mounting all devices overrides the typical Docker devices.
device_flags=()
if [ $mount_devices -ne 0 ]; then
    # Use bind mounts to support plugging and replugging devices
    device_flags+=(--mount "type=bind,src=/dev,dst=/dev")
else
    for dev_ent in input:/dev/input:13 usb:/dev/bus/usb:189; do
        IFS=: read -r dev_kind dev_dst dev_major <<< "$dev_ent"
        [ -d "$TAUGHZ_DEV_DIR/$dev_kind" ] || continue
        # Use bind mounts to support plugging and replugging devices
        device_flags+=(--mount "type=bind,src=$TAUGHZ_DEV_DIR/$dev_kind,dst=$dev_dst,readonly")
        device_flags+=(--device-cgroup-rule "c $dev_major:* rmw")
    done
    # The cgroup rules are overly permissive, for example, allowing keyboard
    # access when we only intend joystick access, therefore we want to disable
    # device node creation to limit the container to only the mounted devices
    if [ ${#device_flags[@]} -ne 0 -a $privileged -eq 0 ]; then
        device_flags+=(--cap-drop MKNOD)
    fi
fi
add_group_flags plugdev device_flags

echo_cmd docker run --rm --tty --interactive --network=host --env "TERM=$TERM" \
    "${privileged_flags[@]}" "${gpu_flags[@]}" "${device_flags[@]}" "${fixed_user_flags[@]}" \
    "${display_flags[@]}" "${audio_flags[@]}" "${mdns_flags[@]}" "${SSH_FLAGS[@]}" \
    "${GPG_FLAGS[@]}" "${PASS_FLAGS[@]}" "${GIT_FLAGS[@]}" "${GH_FLAGS[@]}" "${XPRA_FLAGS[@]}" \
    "${CLAUDE_FLAGS[@]}" "${COPILOT_FLAGS[@]}" "${BAZEL_FLAGS[@]}" "${PIP_FLAGS[@]}" \
    "${UV_FLAGS[@]}" "${JFROG_FLAGS[@]}" "${GCLOUD_FLAGS[@]}" "${host_flags[@]}" \
    "${vol_flags[@]}" "${projects_flags[@]}" "${tz_flags[@]}" \
    "$TARGET_IMAGE"

exit 0
