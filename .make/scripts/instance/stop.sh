#!/usr/bin/env bash
# Stops a SuiteCRM instance of this server, without removing anything: on a
# server that comes back after a failover, its old copy of the prod must not
# run (its scheduled tasks would send emails too). Its directory and data
# stay; it does not start again with the server (stopped containers).
#
# @usage make instance@stop INSTANCE=cyclo-simon
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

INSTANCE="${INSTANCE:-}"
[[ $INSTANCE =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "instance@stop : INSTANCE=<instance> (ex. INSTANCE=cyclo-simon)"
run sudo docker compose -p "$INSTANCE" stop
info "$INSTANCE arrêtée sur $STANDBY_NAME (fichiers et base gardés dans $SUITECRM_DIR/$INSTANCE)."
