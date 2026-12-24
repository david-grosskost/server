# ansible: installs a server, or checks an existing one, from a PC, see docs/ansible.md.

ANSIBLE_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: ansible@check ansible@apply ansible@secrets ansible@lint ansible@smoke

ansible@check:
	@$(ANSIBLE_SCRIPTS)/ansible/check.sh

ansible@apply:
	@$(ANSIBLE_SCRIPTS)/ansible/apply.sh

ansible@secrets:
	@$(ANSIBLE_SCRIPTS)/ansible/secrets.sh

ansible@lint:
	@$(ANSIBLE_SCRIPTS)/ansible/lint.sh

ansible@smoke:
	@$(ANSIBLE_SCRIPTS)/ansible/smoke.sh
