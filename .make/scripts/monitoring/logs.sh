#!/usr/bin/env bash
# Shows the logs of the monitoring itself: its containers, then its timers.
#
# @usage make monitoring@logs [SERVICE=grafana]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@logs
SERVICE="${SERVICE:-}"
[[ $SERVICE =~ ^[a-z-]*$ ]] || die "monitoring@logs : SERVICE invalide : « $SERVICE » (alloy, grafana, loki, prometheus, socket-proxy)"
run monitoring_compose logs --tail 100 ${SERVICE:+"$SERVICE"}
if [ -z "$SERVICE" ] && command -v journalctl >/dev/null; then
  run journalctl -u "$MONITORING_UNIT-*" --no-pager -n 50
fi
