#!/usr/bin/env bash
# Shows the state of the monitoring on this server: containers and memory,
# timers, sites tested, and, on the center, what each server sends, the
# alerts in progress and the size of the data.
#
# @usage make monitoring@status
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@status
info "$MONITORING_SERVER, rôle : $MONITORING_ROLE"
printf '\n'
mapfile -t names < <(docker ps -a --filter "label=com.docker.compose.project=$MONITORING_PROJECT" --format '{{.Names}}')
[ "${#names[@]}" != 0 ] || die "monitoring@status : aucun conteneur → make monitoring@install"
run docker ps -a --filter "label=com.docker.compose.project=$MONITORING_PROJECT" --format 'table {{.Names}}\t{{.Status}}\t{{.Image}}'
run docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}\t{{.CPUPerc}}' "${names[@]}"
if command -v systemctl >/dev/null; then
  run systemctl list-timers "$MONITORING_UNIT-*" --no-pager
fi

printf '\n'
info "Sites testés depuis ce serveur :"
grep -oE '"site": "[^"]*"' "$MONITORING_DATA_DIR/state/sites.json" 2>/dev/null | cut -d'"' -f4 | sed 's|^|    https://|' || info "  aucun"

if [ "$MONITORING_ROLE" = center ]; then
  printf '\n'
  info "Serveurs (1 : envoie ses mesures, 0 : muet) et sites (1 : répond) :"
  prometheus_query '{__name__=~"monitoring:(server|site)_up"}' | sed -E 's/^monitoring:(server|site)_up/    /; s/ @\[.*//'
  printf '\n'
  info "Alertes en cours :"
  alerts="$(grafana_api GET '/api/alertmanager/grafana/api/v2/alerts?active=true' | grep -oE '"summary": *"[^"]*"' | cut -d'"' -f4 || true)"
  while read -r alert; do info "  ${alert:-aucune}"; done <<< "$alerts"
  printf '\n'
  info "Données : $(du -sh "$MONITORING_DATA_DIR/prometheus" 2>/dev/null | cut -f1) de mesures, $(du -sh "$MONITORING_DATA_DIR/loki" 2>/dev/null | cut -f1) de journaux"
  info "E-mail : $(email_enabled && printf '%s' "$MONITORING_EMAIL" || printf 'non réglé') ; Suite Manager : $(webhook_enabled && printf '%s' "$MONITORING_WEBHOOK_URL" || printf 'non réglé') ; témoin extérieur : $([ -f "$MONITORING_PING_FILE" ] && printf 'réglé' || printf 'non réglé')"
fi
printf '\n'
