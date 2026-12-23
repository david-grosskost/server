#!/usr/bin/env bash
# On the center: tells CrowdSec, the firewall of the reverse proxy, that our
# own servers may send. Their logs quote real attacks, which it would take for
# attacks, and ban the server. The allowlist holds the public addresses of the
# center and of the servers with an identity (make monitoring@agent), nothing
# else; it is brought up to date each time, e.g. after a change of address.
# Kept in CrowdSec's own data: the reverse-proxy repository is not changed.
# What it costs: a request coming from one of these servers is no longer
# examined, whatever the site.
#
# @usage make monitoring@allow
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@allow center
if [ "$(docker inspect -f '{{.State.Running}}' "$MONITORING_CROWDSEC" 2>/dev/null)" != true ]; then
  info "⚠ CrowdSec ($MONITORING_CROWDSEC) ne tourne pas : rien à autoriser. Le relancer, puis make monitoring@allow"
  exit 0
fi

# Runs CrowdSec's command line.
cscli () { docker exec "$MONITORING_CROWDSEC" cscli "$@"; }

wanted=" "
while read -r server; do
  addresses="$(getent ahostsv4 "$server" | awk '{ print $1 }' | sort -u || true)"
  if [ -z "$addresses" ]; then
    info "⚠ $server : adresse introuvable (DNS), pas autorisé"
    continue
  fi
  for address in $addresses; do
    # /etc/hosts may name this machine 127.0.1.1.
    case $address in 127.*) address="$(server_ip)" ;; esac
    [ -n "$address" ] && [[ $wanted != *" $address "* ]] || continue
    wanted+="$address "
    info "$server : $address"
  done
done < <(monitoring_servers)

if ! cscli allowlists inspect "$MONITORING_ALLOWLIST" >/dev/null 2>&1; then
  cscli allowlists create "$MONITORING_ALLOWLIST" -d "Nos serveurs (make monitoring@allow)"
fi
present="$(cscli allowlists inspect "$MONITORING_ALLOWLIST" -o json | grep -oE '"value": *"[^"]+"' | cut -d'"' -f4 | tr '\n' ' ' || true)"
for address in $present; do
  [[ $wanted == *" $address "* ]] || cscli allowlists remove "$MONITORING_ALLOWLIST" "$address"
done
for address in $wanted; do
  [[ " $present" == *" $address "* ]] || cscli allowlists add "$MONITORING_ALLOWLIST" "$address"
  # Banned before being allowed.
  cscli decisions delete --ip "$address" >/dev/null 2>&1 || true
done
info "Liste d'autorisation CrowdSec à jour ($MONITORING_ALLOWLIST) ; appliquée en une minute."
