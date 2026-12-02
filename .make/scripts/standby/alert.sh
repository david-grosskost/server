#!/usr/bin/env bash
# Sets the alert of the hourly copy (Healthchecks.io), as make backup@alert
# does for the nightly backup. Its check: period 1 hour, grace 1 hour.
#
# @usage make standby@alert
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

ALERT_FILE="$STANDBY_PING_FILE" ALERT_NAME="la copie de secours horaire" \
  exec "$(dirname "$0")/../backup/alert.sh"
