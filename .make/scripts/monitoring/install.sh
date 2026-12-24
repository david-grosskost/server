#!/usr/bin/env bash
# Installs the monitoring on this server: asks for its settings (.env) and
# secrets (secrets/monitoring/), starts the containers, and schedules what
# runs every minute. Two roles (MONITORING_ROLE):
# - center, on one server: Grafana, Prometheus, Loki, and its own agent;
# - agent, on the others: sends everything to the center, with the identity
#   made there by make monitoring@agent.
# Safe to run again: Enter keeps each setting as it is, « - » empties it.
# Writes into /etc/systemd/system: asks for sudo.
#
# @usage make monitoring@install
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_distinct_addresses monitoring@install
for cmd in docker openssl curl systemctl sudo; do
  command -v "$cmd" >/dev/null || die "monitoring@install : $cmd introuvable (serveur Linux uniquement)"
done
[ "$(id -u)" != 0 ] || die "monitoring@install : à lancer avec l'utilisateur du serveur (ex. ubuntu), pas root"
[ -f "$SETTINGS_FILE" ] || die "monitoring@install : $SETTINGS_FILE absent → make app@install"

# Asks for a setting of .env and saves it.
#
# @param string $1 Name
# @param string $2 Question
# @param string $3 Proposed when it has no value yet, may be empty
ask_setting () {
  local current="${!1:-}" answer
  current="${current:-$3}"
  read -r -p "  $2${current:+ [$current]} : " answer
  case $answer in
    '') answer="$current" ;;
    -) answer="" ;;
  esac
  save_setting "$1" "$answer"
}

printf '\n  Surveillance de ce serveur\n  Entrée garde la valeur entre crochets, « - » la vide.\n\n'

ask_setting MONITORING_ROLE "Rôle : center (Grafana, un seul serveur) ou agent (les autres)" ""
case $MONITORING_ROLE in center|agent) ;; *) die "monitoring@install : répondre center ou agent" ;; esac
ask_setting MONITORING_SERVER "Adresse complète de ce serveur (ex. vps-ovh.$DNS_ZONE)" ""
require_monitoring monitoring@install
prepare_monitoring_directories

if [ "$MONITORING_ROLE" = center ]; then
  for network in proxy "$MONITORING_SMTP_NETWORK"; do
    docker network inspect "$network" >/dev/null 2>&1 \
      || die "monitoring@install : réseau Docker $network absent (proxy : dépôt reverse-proxy ; $FIREWALL_NETWORK : make firewall@install)"
  done
  ask_setting MONITORING_SITES "Adresses à surveiller en plus des prods, séparées par des espaces" "suite-manager.$DNS_ZONE"

  printf '\n  Alertes par e-mail (facultatif)\n'
  ask_setting MONITORING_EMAIL "Adresse qui reçoit les alertes" ""
  if [ -n "$MONITORING_EMAIL" ]; then
    ask_setting MONITORING_SMTP_USER "Compte Gmail qui les envoie" "$MONITORING_EMAIL"
    info "Son mot de passe d'application (https://myaccount.google.com/apppasswords). Rien ne s'affiche."
    ask_secret "Mot de passe$([ -s "$MONITORING_SECRETS_DIR/smtp-password" ] && printf ' (Entrée : garder le même)')" "$MONITORING_SECRETS_DIR/smtp-password"
  fi

  printf '\n  Notifications par le Suite Manager (facultatif)\n'
  ask_setting MONITORING_WEBHOOK_URL "Adresse appelée" "https://suite-manager.$DNS_ZONE/webhooks/grafana"
  if [ -n "$MONITORING_WEBHOOK_URL" ] && [ ! -s "$MONITORING_SECRETS_DIR/webhook-secret" ]; then
    ( umask 077 && openssl rand -hex 32 | tr -d '\r\n' > "$MONITORING_SECRETS_DIR/webhook-secret" )
    info "Secret de l'appel généré ($MONITORING_SECRETS_DIR/webhook-secret)."
  fi

  if [ ! -s "$MONITORING_SECRETS_DIR/grafana-admin-password" ]; then
    ( umask 077 && openssl rand -hex 20 | tr -d '\r\n' > "$MONITORING_SECRETS_DIR/grafana-admin-password" )
    info "Mot de passe de Grafana généré ($MONITORING_SECRETS_DIR/grafana-admin-password)."
  fi
else
  printf '\n  Identifiant de ce serveur, créé sur le centre par : make monitoring@agent SERVER=%s\n' "$MONITORING_SERVER"
  ask_secret "Mot de passe$([ -s "$MONITORING_SECRETS_DIR/push-password" ] && printf ' (Entrée : garder le même)')" "$MONITORING_SECRETS_DIR/push-password"
  [ -s "$MONITORING_SECRETS_DIR/push-password" ] || die "monitoring@install : sans mot de passe, le centre refuse ce serveur"
  # An empty message: refused as such (4xx) once the identity is accepted.
  code="$(printf 'user = "%s:%s"\n' "$MONITORING_SERVER" "$(cat "$MONITORING_SECRETS_DIR/push-password")" \
    | curl -s -m 15 -K - -o /dev/null -w '%{http_code}' -X POST "https://$MONITORING_PUSH_HOST/loki/api/v1/push" || true)"
  case $code in
    401) die "monitoring@install : le centre refuse cet identifiant (adresse du serveur ou mot de passe)" ;;
    403) die "monitoring@install : bloqué par le pare-feu applicatif du centre → y lancer make monitoring@allow" ;;
    000|404|5*) die "monitoring@install : centre injoignable sur https://$MONITORING_PUSH_HOST (réponse $code)" ;;
  esac
  info "Identifiant accepté par le centre."
fi

printf '\n'
"$SCRIPTS/monitoring/collect.sh"
start_monitoring
"$SCRIPTS/monitoring/schedule.sh"

if [ "$MONITORING_ROLE" = center ]; then
  info "Démarrage de Grafana (une minute au plus)…"
  ready=0
  for _ in $(seq 60); do
    if grafana_api GET /api/health >/dev/null 2>&1; then ready=1; break; fi
    sleep 1
  done
  [ "$ready" = 1 ] || die "monitoring@install : Grafana ne répond pas → make monitoring@logs SERVICE=grafana"
  "$SCRIPTS/monitoring/allow.sh"
  cat <<MSG

  Centre prêt : https://$MONITORING_GRAFANA_HOST (utilisateur : admin)
  Son mot de passe, à copier dans le gestionnaire de mots de passe :
    cat $PWD/$MONITORING_SECRETS_DIR/grafana-admin-password

  Ensuite, ici :
    make monitoring@alert     prévenu si ce serveur tombe (Healthchecks.io)
    make monitoring@agent SERVER=<adresse d'un autre serveur>
    make monitoring@token     jeton du Suite Manager
    make monitoring@test      fausse alerte, de bout en bout

MSG
else
  cat <<MSG

  Agent prêt : les mesures arrivent dans une à deux minutes sur
  https://$MONITORING_GRAFANA_HOST. Vérifier : make monitoring@status

MSG
fi
