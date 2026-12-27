#!/bin/bash

# Copyright (c) 2026 Tim Perkins

set -o errexit
set -o nounset
set -o pipefail
IFS=$'\n\t'

# Installs pinned versions of the tools for the agent user. Each binary has the
# version in its name, with a link to the current one in the bin directory.

INSTALL_DIR="${INSTALL_DIR:-/usr/local/lib/as-agent}"

# You can use the following URL to determine the current stable version:
# https://downloads.claude.ai/claude-code-releases/stable

CLAUDE_VERSION="2.1.352"
CLAUDE_PLATFORM="linux-x64"
CLAUDE_RELEASES="https://downloads.claude.ai/claude-code-releases"
CLAUDE_URL="$CLAUDE_RELEASES/$CLAUDE_VERSION/$CLAUDE_PLATFORM/claude"
CLAUDE_SHA256SUM="8bc94a846d365351c589c3e249b3c15de0f4fa7b17e32b903ad137d9cfdfa2fa"

# You can find the official checksum here:
# https://downloads.claude.ai/claude-code-releases/$CLAUDE_VERSION/manifest.json

# You can use the following URL to determine the current stable version:
# https://api.github.com/repos/github/copilot-cli/releases/latest

COPILOT_VERSION="1.0.129"
COPILOT_PLATFORM="linux-x64"
COPILOT_RELEASES="https://github.com/github/copilot-cli/releases/download"
COPILOT_URL="$COPILOT_RELEASES/v$COPILOT_VERSION/copilot-$COPILOT_PLATFORM.tar.gz"
COPILOT_SHA256SUM="b505a3226876543e5f24a20fe00916b80ece8d349a78e7ab6d37dcb368bddf87"

# You can find the official checksums here:
# https://github.com/github/copilot-cli/releases/download/v$COPILOT_VERSION/SHA256SUMS.txt

TMP_DIR=$(mktemp -d); readonly TMP_DIR
trap "rm -rf ${TMP_DIR@Q}" EXIT

# Usage: download URL SHA256SUM FILE
#
# Downloads a file, and verifies the checksum.
function download() {
    local url=$1
    local sha256sum=$2
    local file=$3
    curl -fL -o $file "$url" >&2
    echo "$sha256sum  $file" | sha256sum --quiet -c - >&2
}

# Usage: install_tool NAME VERSION BINARY
#
# Installs the binary, points the link at it, and removes other versions.
function install_tool() {
    local name=$1
    local version=$2
    local binary=$3
    install -D -m 755 $binary $INSTALL_DIR/$name-$version
    install -d -m 755 $INSTALL_DIR/bin
    ln -sfn ../$name-$version $INSTALL_DIR/bin/$name
    find $INSTALL_DIR -maxdepth 1 -type f -name "$name-*" ! -name "$name-$version" -delete
    echo "Installed: $name $version" >&2
}

if [ $INSTALL_DIR/bin/claude -ef $INSTALL_DIR/claude-$CLAUDE_VERSION ]; then
    echo "Already installed: claude $CLAUDE_VERSION" >&2
else
    download "$CLAUDE_URL" $CLAUDE_SHA256SUM $TMP_DIR/claude
    install_tool claude $CLAUDE_VERSION $TMP_DIR/claude
fi

if [ $INSTALL_DIR/bin/copilot -ef $INSTALL_DIR/copilot-$COPILOT_VERSION ]; then
    echo "Already installed: copilot $COPILOT_VERSION" >&2
else
    download "$COPILOT_URL" $COPILOT_SHA256SUM $TMP_DIR/copilot.tar.gz
    tar -xzOf $TMP_DIR/copilot.tar.gz copilot > $TMP_DIR/copilot
    install_tool copilot $COPILOT_VERSION $TMP_DIR/copilot
fi

exit 0
