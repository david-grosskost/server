#!/usr/bin/env bash
# Stops a SuiteCRM instance of this server, without removing anything: on a
# server that comes back after a failover, its old copy of the prod must not
# run (its scheduled tasks would send emails too). Its directory and data
# stay; it does not start again with the server (stopped containers). The
# monitoring is told it is on purpose: no alert until it starts again.
#
# @usage make instance@stop INSTANCE=cyclo-simon
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

INSTANCE="${INSTANCE:-}"
[[ $INSTANCE =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "instance@stop : INSTANCE=<instance> (ex. INSTANCE=cyclo-simon)"
# Before the stop, so that no alert goes out meanwhile.
mkdir -p "$INSTANCE_STOPPED_DIR"
touch "$INSTANCE_STOPPED_DIR/$INSTANCE"
run sudo docker compose -p "$INSTANCE" stop \
  || { rm -f "$INSTANCE_STOPPED_DIR/$INSTANCE"; die "instance@stop : arrêt de $INSTANCE en échec"; }
info "$INSTANCE arrêtée sur $STANDBY_NAME (fichiers et base gardés dans $SUITECRM_DIR/$INSTANCE)."
