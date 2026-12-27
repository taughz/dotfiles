# udev/Makefile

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

TAUGHZ_HELPER_SRC := taughz-nodes.sh
TAUGHZ_HELPER := /usr/local/lib/udev/taughz-nodes
TAUGHZ_TMPFILES_SRC := taughz-nodes.tmpfiles.conf
TAUGHZ_TMPFILES := /etc/tmpfiles.d/taughz-nodes.conf
TAUGHZ_RULE_SRC := 99-taughz-nodes.rules
TAUGHZ_RULE := /etc/udev/rules.d/99-taughz-nodes.rules
M64_RULE_SRC := 50-m64-usb-access.rules
M64_RULE := /etc/udev/rules.d/50-m64-usb-access.rules
SC64_RULE_SRC := 50-sc64-usb-access.rules
SC64_RULE := /etc/udev/rules.d/50-sc64-usb-access.rules

.PHONY: all
all:
> @echo "Nothing to build, run 'sudo make install' to install"

.PHONY: check_root
check_root:
> @if [ $$(id -u) -ne 0 ]; then
>     echo "ERROR: Please run this target as root, try 'sudo make install'!" >&2
>     exit 1
> fi

# Creates the device node directories now, not just at the next boot. Triggers
# the rules after loading them, so devices already plugged in are covered.
.PHONY: install
install: check_root $(TAUGHZ_HELPER_SRC) $(TAUGHZ_TMPFILES_SRC) $(TAUGHZ_RULE_SRC) $(M64_RULE_SRC) \
         $(SC64_RULE_SRC)
> install -D -m 755 $(TAUGHZ_HELPER_SRC) $(TAUGHZ_HELPER)
> install -D -m 644 $(TAUGHZ_TMPFILES_SRC) $(TAUGHZ_TMPFILES)
> systemd-tmpfiles --create $(TAUGHZ_TMPFILES)
> install -D -m 644 $(TAUGHZ_RULE_SRC) $(TAUGHZ_RULE)
> install -D -m 644 $(M64_RULE_SRC) $(M64_RULE)
> install -D -m 644 $(SC64_RULE_SRC) $(SC64_RULE)
> udevadm control --reload-rules
> udevadm trigger --subsystem-match=input --action=add
> udevadm trigger --subsystem-match=usb --action=add
