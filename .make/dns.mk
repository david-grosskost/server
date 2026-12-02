# dns: the addresses of the prods (OVH API), for the failover, see docs/secours.md.

DNS_SCRIPTS := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))/scripts

.PHONY: dns@credentials dns@point

dns@credentials:
	@$(DNS_SCRIPTS)/dns/credentials.sh

dns@point:
	@$(DNS_SCRIPTS)/dns/point.sh
