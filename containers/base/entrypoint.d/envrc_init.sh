#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# The envrc is intended as a way for the user to easily customize the
# environment. The file should contain mostly variable assignments, but it can
# contain arbitrary shell script. Watch out!

if [ ! -f "${HOST_ENVRC_FILE:-}" ]; then
    exec "$@"
fi

trap "echo 'ERROR: Failed to source the host envrc file!' >&2" EXIT
set -o allexport
source $HOST_ENVRC_FILE
set +o allexport
trap - EXIT

exec "$@"
