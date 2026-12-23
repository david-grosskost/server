#!/usr/bin/env bash
# Sends a false alert from end to end: a measure of this server says so, the
# center turns it into a critical alert, the e-mail and the notification
# arrive; then it is over, and the message that says so arrives too. About 4
# minutes for the first, 6 more for the second. From the center or another
# server: it goes the way of the real ones.
#
# @usage make monitoring@test
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@test
file="$MONITORING_DATA_DIR/state/test.prom"

# Whatever happens, the false alert ends.
trap 'rm -f "$file"' EXIT
printf '# TYPE monitoring_test_alert gauge\nmonitoring_test_alert 1\n' > "$file.tmp"
mv "$file.tmp" "$file"
info "Fausse alerte déclenchée sur $MONITORING_SERVER. Attente (5 minutes au plus)…"

if [ "$MONITORING_ROLE" = center ]; then
  seen=0
  for _ in $(seq 60); do
    if grafana_api GET '/api/alertmanager/grafana/api/v2/alerts?active=true' 2>/dev/null | grep -q '"rule": *"test"'; then seen=1; break; fi
    sleep 5
  done
  [ "$seen" = 1 ] || die "monitoring@test : l'alerte n'est pas arrivée dans Grafana → make monitoring@logs"
  info "Alerte vue par Grafana. L'e-mail et la notification partent dans la minute."
  # group_wait, then the sending.
  sleep "${MONITORING_TEST_HOLD:-60}"
else
  sleep 300
fi
rm -f "$file"
info "Fausse alerte levée : le message « rétabli » arrive dans 6 minutes environ."
info "Rien reçu ? docs/surveillance.md, Dépannage."
