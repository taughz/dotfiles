#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Export TWG CLI credentials, but only if there are credentials present.
# Otherwise just continue without a warning.

if [ $(id -u) -eq 0 ]; then
    exec "$@"
fi

TWG_TOKEN_ENTRY="atlassian/token"
TWG_SITE_ENTRY="atlassian/site"
TWG_EMAIL_ENTRY="atlassian/email"

if [ ! -f "$HOME/.password-store/$TWG_TOKEN_ENTRY.gpg" ]; then
    exec "$@"
fi

# If we have the token, these are required as well
twg_token=$(pass show $TWG_TOKEN_ENTRY 2> /dev/null | head -n 1 || true)
twg_site=$(pass show $TWG_SITE_ENTRY 2> /dev/null | head -n 1 || true)
twg_email=$(pass show $TWG_EMAIL_ENTRY 2> /dev/null | head -n 1 || true)
if [ -z "$twg_token" -o -z "$twg_site" -o -z "$twg_email" ]; then
    echo "WARNING: The token, site, and email are required to authenticate TWG CLI!" >&2
    exec "$@"
fi

export TWG_TOKEN="$twg_token"
export TWG_USER="$twg_email"
export TWG_SITE="$twg_site"

exec "$@"
