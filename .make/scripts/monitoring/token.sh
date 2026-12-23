#!/usr/bin/env bash
# On the center: makes the read-only token of the Suite Manager (a Grafana
# service account, role Viewer: it reads the measures, the logs and the
# alerts, and changes nothing), in secrets/monitoring/suite-manager-token.
# Kept when it still works; RENEW=1 replaces it, the old one is refused at once.
#
# @usage make monitoring@token [RENEW=1]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@token center
name=suite-manager
file="$MONITORING_SECRETS_DIR/suite-manager-token"

# The first number of a key in Grafana's answer (JSON).
#
# @param string $1 Key
json_number () { grep -oE "\"$1\": *[0-9]+" | head -n 1 | grep -oE '[0-9]+$' || true; }

works=0
if [ -s "$file" ] && [ "${RENEW:-}" != 1 ]; then
  code="$(printf 'header = "Authorization: Bearer %s"\n' "$(cat "$file")" \
    | docker exec -i "$MONITORING_PROJECT-grafana" curl -s -m 15 -K - -o /dev/null -w '%{http_code}' http://localhost:3000/api/org || true)"
  [ "$code" != 200 ] || works=1
fi

if [ "$works" = 1 ]; then
  info "Jeton du Suite Manager déjà en place, et valable."
else
  account="$(grafana_api GET "/api/serviceaccounts/search?query=$name" | json_number id)"
  # Its old tokens go with it.
  [ -z "$account" ] || grafana_api DELETE "/api/serviceaccounts/$account" >/dev/null
  account="$(grafana_api POST /api/serviceaccounts "{\"name\": \"$name\", \"role\": \"Viewer\"}" | json_number id)"
  [ -n "$account" ] || die "monitoring@token : Grafana n'a pas créé le compte de service"
  key="$(grafana_api POST "/api/serviceaccounts/$account/tokens" "{\"name\": \"$name\"}" | grep -oE '"key": *"[^"]+"' | cut -d'"' -f4)"
  [ -n "$key" ] || die "monitoring@token : Grafana n'a pas créé le jeton"
  ( umask 077 && printf '%s' "$key" > "$file" )
  unset key
  info "Jeton du Suite Manager créé ($file), en lecture seule."
fi

cat <<MSG

  À mettre dans le .env du Suite Manager (/srv/suite-manager/.env), jamais dans un chat :

    GRAFANA_URL=https://$MONITORING_GRAFANA_HOST
    GRAFANA_TOKEN=           → cat $PWD/$file
    GRAFANA_WEBHOOK_SECRET=  → cat $PWD/$MONITORING_SECRETS_DIR/webhook-secret

MSG
