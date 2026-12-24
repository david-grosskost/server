#!/usr/bin/env bash
# On the center, every 5 minutes: checks that the monitoring itself works,
# then tells the external witness (make monitoring@alert). When something is
# wrong, the signal is not sent, only a note that says what (/log):
# Healthchecks.io writes once its grace time is over, so that an update or a
# restart alerts nobody.
#
# Checked: Grafana, through its public address; Prometheus and Loki; recent
# measures from each server, and its list of sites up to date. A server with
# an identity that never sent anything is not installed yet: not a failure.
#
# Programs that have just started (installation, update, restart of Docker or
# of the server) take a minute or two to answer, and to give the first
# measures: they are asked again meanwhile.
#
# @usage make monitoring@witness
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@witness center
# Seconds after its start during which the monitoring may not be ready.
START_TIME=180

# Fills problems, and notes (what is not a failure).
look () {
  local up server
  problems=() notes=()

  curl -fsS -m 15 -o /dev/null "https://$MONITORING_GRAFANA_HOST/api/health" 2>/dev/null \
    || problems+=("Grafana ne répond pas sur https://$MONITORING_GRAFANA_HOST")
  docker exec "$MONITORING_PROJECT-prometheus" wget -q -T 10 -O /dev/null http://loki:3100/ready 2>/dev/null \
    || problems+=("Loki (journaux) ne répond pas")

  if up="$(prometheus_query 'monitoring:server_up' 2>/dev/null)"; then
    while read -r server; do
      case "$(grep -F "server=\"$server\"" <<< "$up" | sed -E 's/.*=> ([0-9.]+) .*/\1/')" in
        1) ;;
        0) problems+=("$server n'envoie plus de mesures") ;;
        *) if [ "$server" = "$MONITORING_SERVER" ]; then
             problems+=("aucune mesure de $server")
           else
             notes+=("$server n'a encore rien envoyé : agent pas installé ?")
           fi ;;
      esac
    done < <(monitoring_servers)
    while read -r server; do
      problems+=("$server : liste des sites et conteneurs plus rafraîchie (srv-monitoring-collect)")
    done < <(prometheus_query 'time() - max by (server) (node_textfile_mtime_seconds{file=~".*containers.prom"}) > 600' 2>/dev/null \
      | sed -nE 's/.*server="([^"]+)".*/\1/p')
  else
    problems+=("Prometheus (mesures) ne répond pas")
  fi
}

started="$(docker inspect -f '{{.State.StartedAt}}' "$MONITORING_PROJECT-prometheus" 2>/dev/null || true)"
ready_by=0
[ -z "$started" ] || ready_by=$(($(date -d "$started" +%s) + START_TIME))
look
while [ "${#problems[@]}" != 0 ] && [ "$(date +%s)" -lt "$ready_by" ]; do
  sleep 5
  look
done
for note in "${notes[@]}"; do info "$note"; done

if [ "${#problems[@]}" = 0 ]; then
  healthcheck_ping "$MONITORING_PING_FILE" "" "Surveillance en marche."
  [ ! -t 1 ] || info "Surveillance en marche$([ -f "$MONITORING_PING_FILE" ] && printf ', signal envoyé' || printf ' ; pas de témoin extérieur → make monitoring@alert')."
  exit 0
fi
text="$(printf '%s\n' "${problems[@]}")"
healthcheck_ping "$MONITORING_PING_FILE" /log "$text"
die "monitoring@witness : pas de signal envoyé :
$text"
