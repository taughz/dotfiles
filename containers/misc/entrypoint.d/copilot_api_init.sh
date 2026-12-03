#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Start the Copilot API proxy in the background, but only if it is enabled.
# Otherwise just continue without a warning.

if [ $(id -u) -eq 0 -o "${COPILOT_API_ENABLE:-0}" != "1" ]; then
    exec "$@"
fi

COPILOT_API_TOKEN_ENTRY="github/copilot-api-token"
COPILOT_API_SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/copilot-api.sock"
COPILOT_API_ACCOUNT_TYPE="${COPILOT_API_ACCOUNT_TYPE:-enterprise}"
COPILOT_API_LOG_FILE="$HOME/.local/state/copilot-api.log"

if [ ! -f "$HOME/.password-store/$COPILOT_API_TOKEN_ENTRY.gpg" ]; then
    echo "WARNING: The Copilot API token is required to start Copilot API!" >&2
    exec "$@"
fi

mkdir -p $(dirname $COPILOT_API_LOG_FILE)
rm -f $COPILOT_API_SOCKET
pass show $COPILOT_API_TOKEN_ENTRY 2> /dev/null | head -n 1 \
    | NO_COLOR=1 COPILOT_API_SOCKET=$COPILOT_API_SOCKET setsid copilot-api start \
        --account-type $COPILOT_API_ACCOUNT_TYPE --github-token-stdin \
        &> $COPILOT_API_LOG_FILE &

exec "$@"
