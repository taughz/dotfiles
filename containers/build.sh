#!/bin/bash

# Copyright (c) 2023 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

HN2B="${HN2B:-hn2b.sh}"

IMAGE_REPO="ghcr.io/taughz/dev"
DEFAULT_TARGET_TAG="built"

N64_BUILDER_REPO="ghcr.io/taughz/dev-n64-builder"
EMACS_BUILDER_REPO="ghcr.io/taughz/dev-emacs-builder"
DOOM_CACHE_REPO="ghcr.io/taughz/dev-doom-cache"

IMAGES=("BASE" "AGENT" "CPP" "PYTHON" "ROS" "EMSDK" "N64" "MISC" "EMACS" "XPRA" "USER")

declare -A IMAGE_DIRS=(
    ["BASE"]="$SCRIPT_DIR/base"
    ["AGENT"]="$SCRIPT_DIR/agent"
    ["CPP"]="$SCRIPT_DIR/cpp"
    ["PYTHON"]="$SCRIPT_DIR/python"
    ["ROS"]="$SCRIPT_DIR/ros"
    ["EMSDK"]="$SCRIPT_DIR/emsdk"
    ["N64"]="$SCRIPT_DIR/n64"
    ["N64_BUILDER"]="$SCRIPT_DIR/n64/n64_builder"
    ["MISC"]="$SCRIPT_DIR/misc"
    ["EMACS"]="$SCRIPT_DIR/emacs"
    ["EMACS_BUILDER"]="$SCRIPT_DIR/emacs/emacs_builder"
    ["DOOM_CACHE"]="$SCRIPT_DIR/emacs/doom_cache"
    ["XPRA"]="$SCRIPT_DIR/xpra"
    ["USER"]="$SCRIPT_DIR/user"
)

# Usage: show_usage
#
# Prints help message for this script.
function show_usage() {
    cat <<EOF >&2
Usage: $(basename "$0") [-t | --tag TAG] [-a | --all] [-b | --agent]
            [-c | --cpp] [-p | --python] [-r | --ros] [-w | --emsdk]
            [-s | --n64] [-m | --misc] [-e | --emacs] [-x | --xpra]
            [-u | --user] [-k | --no-cache] [-n | --name] [-l | --log]
            [-h | --help]

Make the Taughz development image.

    -t | --tag TAG      Tag the image with the given tag
    -a | --all          Build all layers (except Xpra and user)
    -b | --agent        Build the agent layer
    -c | --cpp          Build the C++ layer
    -p | --python       Build the Python layer
    -r | --ros          Build the ROS layer
    -w | --emsdk        Build the EMSDK (Emscripten) layer
    -s | --n64          Build the N64 layer
    -m | --misc         Build the miscellaneous layer
    -e | --emacs        Build the Emacs layer
    -x | --xpra         Build the Xpra layer
    -u | --user         Build the user layer
    -k | --no-cache     Build without using cache
    -n | --name         Display the name of the layer
    -l | --log          Display plain progress during build
    -h | --help         Display this help message
EOF
}

# Default options
target_tag=$DEFAULT_TARGET_TAG
declare -A layer_requested=(
    ["BASE"]=1
    ["AGENT"]=0
    ["CPP"]=0
    ["PYTHON"]=0
    ["ROS"]=0
    ["EMSDK"]=0
    ["N64"]=0
    ["MISC"]=0
    ["EMACS"]=0
    ["XPRA"]=0
    ["USER"]=0
)
no_cache=0
show_name=0
show_log=0

# Convert long options to short options, preserving order
for arg in "$@"; do
    case "$arg" in
        "--tag") set -- "$@" "-t";;
        "--all") set -- "$@" "-a";;
        "--agent") set -- "$@" "-b";;
        "--cpp") set -- "$@" "-c";;
        "--python") set -- "$@" "-p";;
        "--ros") set -- "$@" "-r";;
        "--emsdk") set -- "$@" "-w";;
        "--n64") set -- "$@" "-s";;
        "--misc") set -- "$@" "-m";;
        "--emacs") set -- "$@" "-e";;
        "--xpra") set -- "$@" "-x";;
        "--user") set -- "$@" "-u";;
        "--no-cache") set -- "$@" "-k";;
        "--name") set -- "$@" "-n";;
        "--log") set -- "$@" "-l";;
        "--help") set -- "$@" "-h";;
        *) set -- "$@" "$arg";;
    esac
    shift
done

# Parse short options using getopts
while getopts "t:abcprwsmexuknlh" arg &> /dev/null; do
    case "$arg" in
        "t") target_tag=$OPTARG;;
        "a") for co in "${IMAGES[@]}"; do
                 [ "$co" = "XPRA" -o  "$co" = "USER" ] || layer_requested[$co]=1
             done;;
        "b") layer_requested["AGENT"]=1;;
        "c") layer_requested["CPP"]=1;;
        "p") layer_requested["PYTHON"]=1;;
        "r") layer_requested["ROS"]=1;;
        "w") layer_requested["EMSDK"]=1;;
        "s") layer_requested["N64"]=1;;
        "m") layer_requested["MISC"]=1;;
        "e") layer_requested["EMACS"]=1;;
        "x") layer_requested["XPRA"]=1;;
        "u") layer_requested["USER"]=1;;
        "k") no_cache=1;;
        "n") show_name=1;;
        "l") show_log=1;;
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

# Check for Docker
if ! command -v docker &> /dev/null && [ $show_name -eq 0 ]; then
    echo "ERROR: Docker is required!" >&2
    exit 1
fi

# Check for HN2B
if ! command -v $HN2B &> /dev/null; then
    echo "ERROR: HN2B is required!" >&2
    exit 1
fi

# Add extra build arguments
extra_args=()
if [ $no_cache -ne 0 ]; then
    extra_args+=("--no-cache")
fi
if [ $show_name -ne 0 ]; then
    extra_args+=("--name")
fi
if [ $show_log -ne 0 ]; then
    extra_args+=("--log")
fi

# Get the N64 builder image ready
pre_n64_args=()
if [ ${layer_requested["N64"]} -ne 0 ]; then
    hn2b_output=$($HN2B --script \
        "${extra_args[@]}" --file Containerfile $N64_BUILDER_REPO \
        "${IMAGE_DIRS['N64_BUILDER']}")
    n64_builder_image=$(echo "$hn2b_output" | grep -Po "(?<=GENERATED_IMAGE=).*")
    pre_n64_args+=(--arg "N64_BUILDER_IMAGE=$n64_builder_image")
fi

# Get the Emacs builder and Doom cache images ready
pre_emacs_args=()
if [ ${layer_requested["EMACS"]} -ne 0 ]; then
    hn2b_output=$($HN2B --script \
        "${extra_args[@]}" --file Containerfile $EMACS_BUILDER_REPO \
        "${IMAGE_DIRS['EMACS_BUILDER']}")
    emacs_builder_image=$(echo "$hn2b_output" | grep -Po "(?<=GENERATED_IMAGE=).*")
    pre_emacs_args+=(--arg "EMACS_BUILDER_IMAGE=$emacs_builder_image")
    hn2b_output=$($HN2B --script \
        "${extra_args[@]}" "${pre_emacs_args[@]}" --file Containerfile $DOOM_CACHE_REPO \
        "${IMAGE_DIRS['DOOM_CACHE']}")
    doom_cache_image=$(echo "$hn2b_output" | grep -Po "(?<=GENERATED_IMAGE=).*")
    pre_emacs_args+=(--arg "DOOM_CACHE_IMAGE=$doom_cache_image")
fi

# Get the user data ready
pre_user_args=()
if [ ${layer_requested["USER"]} -ne 0 ]; then
    passwd_ent=$(getent passwd $(id -u))
    user_name=$(echo $passwd_ent | cut -d : -f 1)
    user_uid=$(echo $passwd_ent | cut -d : -f 3)
    user_gid=$(echo $passwd_ent | cut -d : -f 4)
    user_fullname=$(echo $passwd_ent | cut -d : -f 5 | cut -d , -f 1)
    pre_user_args=(
        --arg "CUSTOM_DEV_USER=$user_name"
        --arg "CUSTOM_DEV_USER_UID=$user_uid"
        --arg "CUSTOM_DEV_USER_GID=$user_gid"
        --arg "CUSTOM_DEV_USER_FULLNAME=$user_fullname"
    )
    # Also pass along the host device group IDs, so these groups have names inside
    # the container (this is just cosmetic)
    for group in video render plugdev; do
        gid=$(getent group $group | cut -d : -f 3 | head -n 1 || true)
        if [ -n "$gid" ]; then
            pre_user_args+=(--arg "CUSTOM_${group^^}_GID=$gid")
        fi
    done
fi

# Loop through using the previous image as the base image
generated_image=""
for image in "${IMAGES[@]}"; do
    if [ ${layer_requested[$image]} -eq 0 ]; then
        continue
    fi
    base_image_args=()
    if [ -n "$generated_image" ]; then
        base_image_args=(--base "$generated_image")
    fi
    n64_args=()
    if [ $image = "N64" ]; then
        n64_args=("${pre_n64_args[@]}")
    fi
    emacs_args=()
    if [ $image = "EMACS" ]; then
        emacs_args=("${pre_emacs_args[@]}")
    fi
    user_args=()
    if [ $image = "USER" ]; then
        user_args=("${pre_user_args[@]}")
    fi
    hn2b_output=$($HN2B --script \
        "${extra_args[@]}" "${base_image_args[@]}" "${n64_args[@]}" "${emacs_args[@]}" \
        "${user_args[@]}" --file Containerfile $IMAGE_REPO "${IMAGE_DIRS[$image]}")
    generated_image=$(echo "$hn2b_output" | grep -Po "(?<=GENERATED_IMAGE=).*")
done

if [ $show_name -ne 0 ]; then
    echo $generated_image
    exit 0
fi

# Tag the final image with the target tag
docker tag $generated_image $TARGET_IMAGE >&2
echo "Tagged: $TARGET_IMAGE"

exit 0
