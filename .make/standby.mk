# standby: hourly copy of the prod instances to the standby server, see docs/secours.md.

STANDBY_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: standby@init standby@authorize standby@run standby@snapshots standby@schedule standby@logs standby@alert

standby@init:
	@$(STANDBY_SCRIPTS)/standby/init.sh

standby@authorize:
	@$(STANDBY_SCRIPTS)/standby/authorize.sh

standby@run:
	@$(STANDBY_SCRIPTS)/standby/run.sh

standby@snapshots:
	@$(STANDBY_SCRIPTS)/standby/snapshots.sh

standby@schedule:
	@$(STANDBY_SCRIPTS)/standby/schedule.sh

standby@logs:
	@$(STANDBY_SCRIPTS)/standby/logs.sh

standby@alert:
	@$(STANDBY_SCRIPTS)/standby/alert.sh
