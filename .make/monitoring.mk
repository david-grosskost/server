# monitoring: measures, logs and alerts of the servers and of the clients, see docs/surveillance.md.

MONITORING_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: monitoring@install monitoring@agent monitoring@allow monitoring@token monitoring@alert monitoring@update monitoring@status monitoring@logs monitoring@test monitoring@uninstall monitoring@collect monitoring@backups monitoring@witness monitoring@check monitoring@smoke

monitoring@install:
	@$(MONITORING_SCRIPTS)/monitoring/install.sh

monitoring@agent:
	@$(MONITORING_SCRIPTS)/monitoring/agent.sh

monitoring@allow:
	@$(MONITORING_SCRIPTS)/monitoring/allow.sh

monitoring@token:
	@$(MONITORING_SCRIPTS)/monitoring/token.sh

monitoring@alert:
	@$(MONITORING_SCRIPTS)/monitoring/alert.sh

monitoring@update:
	@$(MONITORING_SCRIPTS)/monitoring/update.sh

monitoring@status:
	@$(MONITORING_SCRIPTS)/monitoring/status.sh

monitoring@logs:
	@$(MONITORING_SCRIPTS)/monitoring/logs.sh

monitoring@test:
	@$(MONITORING_SCRIPTS)/monitoring/test.sh

monitoring@uninstall:
	@$(MONITORING_SCRIPTS)/monitoring/uninstall.sh

monitoring@collect:
	@$(MONITORING_SCRIPTS)/monitoring/collect.sh

monitoring@backups:
	@$(MONITORING_SCRIPTS)/monitoring/backups.sh

monitoring@witness:
	@$(MONITORING_SCRIPTS)/monitoring/witness.sh

monitoring@check:
	@$(MONITORING_SCRIPTS)/monitoring/check.sh

monitoring@smoke:
	@$(MONITORING_SCRIPTS)/monitoring/smoke.sh
