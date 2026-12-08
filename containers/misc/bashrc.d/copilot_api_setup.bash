# Copyright (c) 2026 Tim Perkins

# NOTE This script is expected to be sourced!

# Point Claude Code at the Copilot API proxy, but only if it is enabled
if [ "${COPILOT_API_ENABLE:-0}" = "1" ]; then
    export ANTHROPIC_UNIX_SOCKET="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/copilot-api.sock"
    export ANTHROPIC_BASE_URL="http://localhost"
    export ANTHROPIC_AUTH_TOKEN="dummy"
    export ANTHROPIC_DEFAULT_OPUS_MODEL="${COPILOT_API_MODEL:-claude-opus-5.5}"
    export ANTHROPIC_DEFAULT_SONNET_MODEL="claude-sonnet-5.5"
    export ANTHROPIC_MODEL="$ANTHROPIC_DEFAULT_OPUS_MODEL"
    export ANTHROPIC_DEFAULT_HAIKU_MODEL="${COPILOT_API_SMALL_MODEL:-claude-haiku-5.5}"
    export ANTHROPIC_SMALL_FAST_MODEL="$ANTHROPIC_DEFAULT_HAIKU_MODEL"
    export DISABLE_NON_ESSENTIAL_MODEL_CALLS="1"
    export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1"
    export CLAUDE_CODE_PROCESS_WRAPPER="/usr/local/bin/copilot-api-launcher"
fi
