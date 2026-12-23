#!/usr/bin/env bash
# Removes the monitoring from this server: timers, containers and networks.
# The measures and logs stay (data/monitoring), as do the settings and
# secrets: make monitoring@install starts again where it was. DATA=1 also
# deletes the measures and logs, for ever (asks to confirm).
#
# @usage make monitoring@uninstall [DATA=1]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@uninstall
if [ "${DATA:-}" = 1 ]; then
  read -r -p "  Supprimer aussi les mesures et les journaux de $MONITORING_DATA_DIR, pour toujours ? (oui/non) : " answer
  [ "$answer" = oui ] || die "monitoring@uninstall : annulé, rien n'a été supprimé"
fi

if command -v systemctl >/dev/null; then
  for name in collect backups witness; do
    [ -f "/etc/systemd/system/$MONITORING_UNIT-$name.timer" ] || continue
    run sudo systemctl disable --now "$MONITORING_UNIT-$name.timer"
    run sudo rm -f "/etc/systemd/system/$MONITORING_UNIT-$name.timer" "/etc/systemd/system/$MONITORING_UNIT-$name.service"
  done
  run sudo systemctl daemon-reload
fi
prepare_monitoring_directories
run monitoring_compose down --remove-orphans

if [ "${DATA:-}" = 1 ]; then
  # Named one by one: nothing else can go.
  for name in alloy backups generated grafana loki prometheus state; do
    rm -rf "${MONITORING_DATA_DIR:?}/$name"
  done
  info "Surveillance retirée, données supprimées. Réglages et secrets gardés."
else
  info "Surveillance retirée. Données gardées dans $MONITORING_DATA_DIR (DATA=1 pour les supprimer), réglages et secrets aussi."
fi
if [ "$MONITORING_ROLE" = agent ]; then
  info "Sur le centre, pour qu'il ne l'attende plus : make monitoring@agent SERVER=$MONITORING_SERVER REVOKE=1"
else
  info "La liste d'autorisation de CrowdSec reste. La retirer : docker exec $MONITORING_CROWDSEC cscli allowlists delete $MONITORING_ALLOWLIST"
  info "Mettre en pause le contrôle Healthchecks.io, qui n'aura plus de signal."
fi
