# standby: copies of the prod instances to a standby server, and the failover, see docs/secours.md.

STANDBY_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: standby@init standby@authorize standby@run standby@check standby@snapshots standby@forget standby@prune-preview standby@schedule standby@logs standby@alert standby@prepare standby@failover standby@smoke

standby@init:
	@$(STANDBY_SCRIPTS)/standby/init.sh

standby@authorize:
	@$(STANDBY_SCRIPTS)/standby/authorize.sh

standby@run:
	@$(STANDBY_SCRIPTS)/standby/run.sh

standby@check:
	@$(STANDBY_SCRIPTS)/standby/check.sh

standby@snapshots:
	@$(STANDBY_SCRIPTS)/standby/snapshots.sh

standby@forget:
	@$(STANDBY_SCRIPTS)/standby/forget.sh

standby@prune-preview:
	@$(STANDBY_SCRIPTS)/standby/prune-preview.sh

standby@smoke:
	@$(STANDBY_SCRIPTS)/standby/smoke.sh

standby@schedule:
	@$(STANDBY_SCRIPTS)/standby/schedule.sh

standby@logs:
	@$(STANDBY_SCRIPTS)/standby/logs.sh

standby@alert:
	@$(STANDBY_SCRIPTS)/standby/alert.sh

standby@prepare:
	@$(STANDBY_SCRIPTS)/standby/prepare.sh

standby@failover:
	@$(STANDBY_SCRIPTS)/standby/failover.sh
