# sudo: the narrow sudo rules of the deploy user, see docs/sauvegardes.md.

SUDO_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: sudo@install

sudo@install:
	@$(SUDO_SCRIPTS)/sudo/install.sh
