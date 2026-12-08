#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Claude Code starts its background sessions through this launcher. Those
# sessions lose the Copilot API connection settings, and Claude Code ignores the
# socket when it comes from a settings file, so set them again here.

export ANTHROPIC_UNIX_SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/copilot-api.sock"
export ANTHROPIC_BASE_URL="http://localhost"
export ANTHROPIC_AUTH_TOKEN="dummy"

exec "$@"
