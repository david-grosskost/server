#!/usr/bin/env bash
# Shows the log of the hourly copies (systemd journal), and the next run.
#
# @usage make standby@logs
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

run systemctl list-timers "$STANDBY_UNIT.timer" --no-pager
run journalctl -u "$STANDBY_UNIT.service" --no-pager -n 100
