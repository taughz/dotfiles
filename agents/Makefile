# agents/Makefile

SHELL := /bin/bash
.ONESHELL:
.SHELLFLAGS := -o errexit -o nounset -o pipefail -c
.DELETE_ON_ERROR:
MAKEFLAGS += --warn-undefined-variables
MAKEFLAGS += --no-builtin-rules
ifeq ($(origin .RECIPEPREFIX), undefined)
  $(error Please use a version of Make supporting .RECIPEPREFIX)
endif
.RECIPEPREFIX = >

AS_AGENT_SRC := as-agent.sh
AS_AGENT := /usr/local/bin/as-agent
AGENT_SHARE_SRC := agent-share.sh
AGENT_SHARE := /usr/local/bin/agent-share
AGENT_CLONE_SRC := agent-clone.sh
AGENT_CLONE := /usr/local/bin/agent-clone
AGENT_CLAIM_SRC := agent-claim.sh
AGENT_CLAIM := /usr/local/bin/agent-claim
AGENT_STATUS_SRC := agent-status.sh
AGENT_STATUS := /usr/local/bin/agent-status
AGENT_SYNC_SRC := agent-sync.sh
AGENT_SYNC := /usr/local/bin/agent-sync
SUDOERS_SRC := as-agent.sudoers.in
SUDOERS := /etc/sudoers.d/as-agent
INSTALL_USER := install_user.sh
INSTALL_TOOLS := install_tools.sh
LOCKDOWN := lockdown.sh
AGENT_CONFIG ?= $(HOME)/Projects/agent_config

.PHONY: all
all:
> @echo "Nothing to build, run 'sudo make install' to install"

.PHONY: check_root
check_root:
> @if [ $$(id -u) -ne 0 ]; then
>     echo "ERROR: Please run this target as root, try 'sudo make install'!" >&2
>     exit 1
> fi

.PHONY: install
install: install_user install_scripts install_tools
> @echo "Installed, now run 'make lockdown' as yourself, not root"

.PHONY: install_user
install_user: check_root $(INSTALL_USER)
> ./$(INSTALL_USER)

# A broken sudoers file can disable sudo entirely, so check it before installing
.PHONY: install_scripts
install_scripts: install_user $(AS_AGENT_SRC) $(AGENT_SHARE_SRC) $(AGENT_CLONE_SRC)
install_scripts: $(AGENT_CLAIM_SRC) $(AGENT_STATUS_SRC) $(AGENT_SYNC_SRC) $(SUDOERS_SRC)
> install -D -m 755 $(AS_AGENT_SRC) $(AS_AGENT)
> install -D -m 755 $(AGENT_SHARE_SRC) $(AGENT_SHARE)
> install -D -m 755 $(AGENT_CLONE_SRC) $(AGENT_CLONE)
> install -D -m 755 $(AGENT_CLAIM_SRC) $(AGENT_CLAIM)
> install -D -m 755 $(AGENT_STATUS_SRC) $(AGENT_STATUS)
> install -D -m 755 $(AGENT_SYNC_SRC) $(AGENT_SYNC)
> sudoers_tmp=$$(mktemp)
> trap 'rm -f "$$sudoers_tmp"' EXIT
> sed "s/@MAIN_USER@/$$SUDO_USER/" $(SUDOERS_SRC) > "$$sudoers_tmp"
> visudo -cf "$$sudoers_tmp"
> install -D -m 440 "$$sudoers_tmp" $(SUDOERS)

.PHONY: install_tools
install_tools: check_root $(INSTALL_TOOLS)
> ./$(INSTALL_TOOLS)

# Closes the home directory to the agent user, except for the projects
.PHONY: lockdown
lockdown: $(LOCKDOWN)
> ./$(LOCKDOWN)

.PHONY: check_agent_config
check_agent_config:
> @if [ ! -d "$(AGENT_CONFIG)" ]; then
>     echo "ERROR: Missing '$(AGENT_CONFIG)', clone it or set AGENT_CONFIG!" >&2
>     exit 1
> fi

# Makes both users share the same rules and skills. The agent goes first, because
# it checks that it cannot edit any of them.
.PHONY: link
link: check_agent_config
> as-agent "$(AGENT_CONFIG)/link.sh"
> "$(AGENT_CONFIG)/link.sh"
