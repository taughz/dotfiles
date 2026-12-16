# bluetooth/Makefile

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

RESOLUTION_HELPER_SRC := le-address-resolution.sh
RESOLUTION_HELPER := /usr/local/lib/bluetooth/le-address-resolution
RESOLUTION_SERVICE_SRC := le-address-resolution.service
RESOLUTION_SERVICE := /etc/systemd/system/le-address-resolution.service
RESOLUTION_RULE_SRC := 90-le-address-resolution.rules
RESOLUTION_RULE := /etc/udev/rules.d/90-le-address-resolution.rules

.PHONY: all
all:
> @echo "Nothing to build, run 'sudo make install' to install"

.PHONY: check_root
check_root:
> @if [ $$(id -u) -ne 0 ]; then
>     echo "ERROR: Please run this target as root, try 'sudo make install'!" >&2
>     exit 1
> fi

# Starts the service now, so devices already paired are covered without waiting
# for a restart or a resume. Does not wait for it, since it watches for a while.
.PHONY: install
install: check_root $(RESOLUTION_HELPER_SRC) $(RESOLUTION_SERVICE_SRC) $(RESOLUTION_RULE_SRC)
> install -D -m 755 $(RESOLUTION_HELPER_SRC) $(RESOLUTION_HELPER)
> install -D -m 644 $(RESOLUTION_SERVICE_SRC) $(RESOLUTION_SERVICE)
> install -D -m 644 $(RESOLUTION_RULE_SRC) $(RESOLUTION_RULE)
> udevadm control --reload-rules
> systemctl daemon-reload
> systemctl enable $(notdir $(RESOLUTION_SERVICE))
> systemctl start --no-block $(notdir $(RESOLUTION_SERVICE))
