#!/usr/bin/env bash
# Shows the log of the copies and of the image pulls (systemd journal), and
# the next runs.
#
# @usage make standby@logs
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

run systemctl list-timers "$STANDBY_UNIT.timer" "$STANDBY_UNIT-prepare.timer" --no-pager
run journalctl -u "$STANDBY_UNIT.service" -u "$STANDBY_UNIT-prepare.service" --no-pager -n 100
