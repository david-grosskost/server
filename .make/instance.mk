# instance: the SuiteCRM instances of this server, see docs/secours.md.

INSTANCE_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: instance@stop instance@forget

instance@stop:
	@$(INSTANCE_SCRIPTS)/instance/stop.sh

instance@forget:
	@$(INSTANCE_SCRIPTS)/instance/forget.sh
