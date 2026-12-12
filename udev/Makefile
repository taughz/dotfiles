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

JOYSTICK_HELPER_SRC := joystick-nodes.sh
JOYSTICK_HELPER := /usr/local/lib/udev/joystick-nodes
JOYSTICK_TMPFILES_SRC := joystick-nodes.tmpfiles.conf
JOYSTICK_TMPFILES := /etc/tmpfiles.d/joystick-nodes.conf
JOYSTICK_RULE_SRC := 99-joystick-nodes.rules
JOYSTICK_RULE := /etc/udev/rules.d/99-joystick-nodes.rules
M64_RULE_SRC := 50-m64-usb-access.rules
M64_RULE := /etc/udev/rules.d/50-m64-usb-access.rules

.PHONY: all
all:
> @echo "Nothing to build, run 'sudo make install' to install"

.PHONY: check_root
check_root:
> @if [ $$(id -u) -ne 0 ]; then
>     echo "ERROR: Please run this target as root, try 'sudo make install'!" >&2
>     exit 1
> fi

# Creates the joystick node directory now, not just at the next boot. Triggers
# the rules after loading them, so devices already plugged in are covered.
.PHONY: install
install: check_root $(JOYSTICK_HELPER_SRC) $(JOYSTICK_TMPFILES_SRC) $(JOYSTICK_RULE_SRC) $(M64_RULE_SRC)
> install -D -m 755 $(JOYSTICK_HELPER_SRC) $(JOYSTICK_HELPER)
> install -D -m 644 $(JOYSTICK_TMPFILES_SRC) $(JOYSTICK_TMPFILES)
> systemd-tmpfiles --prefix=/dev/input --create
> install -D -m 644 $(JOYSTICK_RULE_SRC) $(JOYSTICK_RULE)
> install -D -m 644 $(M64_RULE_SRC) $(M64_RULE)
> udevadm control --reload-rules
> udevadm trigger --subsystem-match=input --action=add
> udevadm trigger --subsystem-match=usb --action=add
