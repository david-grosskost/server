#!/usr/bin/env bash
# On the center: sets the external witness of the monitoring
# (Healthchecks.io), as make backup@alert does for the nightly backup. When
# this server falls, Grafana falls with it: Healthchecks.io, no longer told
# that all is well (make monitoring@witness, every 5 minutes), sends the
# e-mail. Its check: period 5 minutes, grace 10 minutes.
#
# @usage make monitoring@alert
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@alert center
ALERT_FILE="$MONITORING_PING_FILE" ALERT_NAME="la surveillance" \
  exec "$SCRIPTS/backup/alert.sh"
