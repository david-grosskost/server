# Shared by the monitoring scripts. Sourced, never executed.
# shellcheck shell=bash
# Variables below are used by the scripts that source this file.
# shellcheck disable=SC2034
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# Role of this server (.env): center (Grafana, Prometheus, Loki and an agent)
# or agent (sends everything to the center). Empty: not installed.
MONITORING_ROLE="${MONITORING_ROLE:-}"
# Name of this server in every measure, log and alert: its full address, as
# the Suite Manager knows it.
export MONITORING_SERVER="${MONITORING_SERVER:-}"
# Addresses of the center: Grafana, and the door of the other servers.
export MONITORING_GRAFANA_HOST="${MONITORING_GRAFANA_HOST:-monitoring.$DNS_ZONE}"
export MONITORING_PUSH_HOST="${MONITORING_PUSH_HOST:-monitoring-push.$DNS_ZONE}"
# Addresses tested besides the prod instances, separated by spaces.
MONITORING_SITES="${MONITORING_SITES:-}"
# Alerts by e-mail: who receives them, and the account that sends them (its
# password in secrets/monitoring/smtp-password). Empty: no e-mail.
MONITORING_EMAIL="${MONITORING_EMAIL:-}"
export MONITORING_SMTP_USER="${MONITORING_SMTP_USER:-}"
export MONITORING_SMTP_HOST="${MONITORING_SMTP_HOST:-smtp.gmail.com:587}"
# Tests only: how the mail server encrypts (Grafana's GF_SMTP_STARTTLS_POLICY).
export MONITORING_SMTP_TLS="${MONITORING_SMTP_TLS:-MandatoryStartTLS}"
# Wait before telling about what changed in a problem already told.
MONITORING_GROUP_INTERVAL="${MONITORING_GROUP_INTERVAL:-5m}"
# Alerts to the Suite Manager: the address it is called at. Empty: no call.
MONITORING_WEBHOOK_URL="${MONITORING_WEBHOOK_URL:-}"

# Compose project, and first word of the containers' names.
export MONITORING_PROJECT="${MONITORING_PROJECT:-monitoring}"
export MONITORING_SMTP_NETWORK="${MONITORING_SMTP_NETWORK:-$FIREWALL_NETWORK}"
# Secrets, one file each, readable by this user only.
MONITORING_SECRETS_DIR="${MONITORING_SECRETS_DIR:-secrets/monitoring}"
# Identities of the other servers, on the center: <server> (its password).
MONITORING_AGENTS_DIR="$MONITORING_SECRETS_DIR/agents"
# systemd units: <unit>-collect and <unit>-backups (every minute),
# <unit>-witness (center).
MONITORING_UNIT="srv-monitoring"
# External witness (make monitoring@alert): its Healthchecks.io ping URL.
MONITORING_PING_FILE="secrets/healthcheck-monitoring"
# Allowlist of CrowdSec that holds the addresses of our servers.
MONITORING_ALLOWLIST="srv-monitoring"
MONITORING_CROWDSEC="${MONITORING_CROWDSEC:-reverse-proxy-crowdsec}"

# Stops unless the monitoring is set up on this server.
#
# @param string $1 Command, for the message
# @param string $2 Role it needs, empty for any
require_monitoring () {
  case $MONITORING_ROLE in
    center|agent) ;;
    '') die "$1 : surveillance non installée ici → make monitoring@install" ;;
    *) die "$1 : MONITORING_ROLE invalide dans .env : « $MONITORING_ROLE » (center ou agent)" ;;
  esac
  [[ $MONITORING_SERVER =~ ^[a-z0-9][a-z0-9.-]*$ ]] \
    || die "$1 : MONITORING_SERVER invalide dans .env : « $MONITORING_SERVER » (ex. vps-ovh.david-grosskost.fr)"
  [ -z "${2:-}" ] || [ "$MONITORING_ROLE" = "$2" ] \
    || die "$1 : à lancer sur le centre (ici : MONITORING_ROLE=$MONITORING_ROLE)"
}

# Stops when Grafana and the door of the agents have the same address: the
# reverse proxy would mix them up. Not in require_monitoring: right after a
# git pull, the timers go on with what is installed.
#
# @param string $1 Command, for the message
require_distinct_addresses () {
  [ "${MONITORING_GRAFANA_HOST,,}" != "${MONITORING_PUSH_HOST,,}" ] \
    || die "$1 : MONITORING_GRAFANA_HOST (Grafana) et MONITORING_PUSH_HOST (envois des agents) ont la même adresse : « $MONITORING_PUSH_HOST ». Il en faut deux : corriger $SETTINGS_FILE, ou y retirer ces deux lignes pour reprendre les adresses par défaut."
}

# Writes a setting into .env: replaces its line, or adds it.
#
# @param string $1 Name
# @param string $2 Value
save_setting () {
  local line found=0 tmp
  tmp="$(mktemp "$SETTINGS_FILE.XXXXXX")"
  while IFS= read -r line || [ -n "$line" ]; do
    if [[ $line == "$1="* ]]; then
      [ "$found" = 1 ] || printf '%s=%s\n' "$1" "$2"
      found=1
    else
      printf '%s\n' "$line"
    fi
  done < "$SETTINGS_FILE" > "$tmp"
  [ "$found" = 1 ] || printf '%s=%s\n' "$1" "$2" >> "$tmp"
  # Same file, same owner and rights.
  cat "$tmp" > "$SETTINGS_FILE"
  rm -f "$tmp"
  export "$1=$2"
}

# Asks for a secret, not shown, and writes it into a file of this user only.
# Nothing typed: the file is left as it is (created empty if missing).
#
# @param string $1 Question
# @param string $2 File
ask_secret () {
  local value
  read -r -s -p "  $1 : " value
  printf '\n'
  # Google shows its app passwords in groups of four.
  value="${value//[[:space:]]/}"
  if [ -n "$value" ]; then
    ( umask 077 && printf '%s' "$value" > "$2" )
  fi
  unset value
}

# Directories of the data and of the secrets. The empty files are those the
# containers mount: Docker would create a directory in place of a missing one.
prepare_monitoring_directories () {
  local file
  mkdir -p "$MONITORING_DATA_DIR"/{state,alloy,backups}
  ( umask 077 && mkdir -p "$MONITORING_AGENTS_DIR" )
  [ "$MONITORING_ROLE" = center ] || return 0
  mkdir -p "$MONITORING_DATA_DIR"/{generated,prometheus,loki,grafana}
  for file in smtp-password webhook-secret; do
    [ -f "$MONITORING_SECRETS_DIR/$file" ] || ( umask 077 && : > "$MONITORING_SECRETS_DIR/$file" )
  done
}

# The servers that send measures: the center, and those with an identity.
monitoring_servers () {
  local file
  printf '%s\n' "$MONITORING_SERVER"
  for file in "$MONITORING_AGENTS_DIR"/*; do
    [ -f "$file" ] && printf '%s\n' "${file##*/}"
  done
  return 0
}

# Writes what the center's configuration takes from the settings and the
# identities: the expected servers (Prometheus), who is told (Grafana).
write_generated_files () {
  local server dir="$MONITORING_DATA_DIR/generated" receivers=0
  {
    printf '# Written by make monitoring@*: do not edit.\n'
    printf 'groups:\n  - name: expected\n    rules:\n'
    while read -r server; do
      printf '      - record: monitoring:server_expected\n        expr: vector(1)\n        labels:\n          server: %s\n' "$server"
    done < <(monitoring_servers)
  } > "$dir/servers.yml"

  {
    # shellcheck disable=SC2016 # $__file is Grafana's
    printf '# Written by make monitoring@*: do not edit.\napiVersion: 1\ncontactPoints:\n  - orgId: 1\n    name: destinataires\n    receivers:\n'
    if email_enabled; then
      receivers=1
      cat <<YAML
      - uid: destinataires-email
        type: email
        settings:
          addresses: "$MONITORING_EMAIL"
          singleEmail: true
          subject: '{{ template "surveillance.titre" . }}'
          message: '{{ template "surveillance.message" . }}'
YAML
    fi
    if webhook_enabled; then
      receivers=1
      cat <<YAML
      - uid: destinataires-suite-manager
        type: webhook
        settings:
          url: "$MONITORING_WEBHOOK_URL"
          httpMethod: POST
          authorization_scheme: Bearer
          authorization_credentials: "\$__file{/run/secrets/webhook-secret}"
YAML
    fi
    # Grafana refuses a contact point that tells nobody: this one, without
    # SMTP, sends nothing.
    if [ "$receivers" = 0 ]; then
      printf '      - uid: destinataires-aucun\n        type: email\n        settings:\n          addresses: personne@localhost\n'
    fi
    cat <<YAML
policies:
  - orgId: 1
    receiver: destinataires
    # One message per problem: told once, reminded once a day, and told again
    # when it is over.
    group_by: [alertname, server, client]
    group_wait: 30s
    group_interval: $MONITORING_GROUP_INTERVAL
    repeat_interval: 1d
YAML
  } > "$dir/notifications.yaml"
}

# Whether the alerts go out by e-mail, and to the Suite Manager.
email_enabled () { [ -n "$MONITORING_EMAIL" ] && [ -n "$MONITORING_SMTP_USER" ] && [ -s "$MONITORING_SECRETS_DIR/smtp-password" ]; }
webhook_enabled () { [ -n "$MONITORING_WEBHOOK_URL" ] && [ -s "$MONITORING_SECRETS_DIR/webhook-secret" ]; }

# Prints the identities of the other servers for the reverse proxy
# (htpasswd): hashes only, of long random passwords.
push_users () {
  local file users=()
  for file in "$MONITORING_AGENTS_DIR"/*; do
    [ -s "$file" ] || continue
    users+=("${file##*/}:$(openssl passwd -apr1 -salt "$(printf '%s' "${file##*/}" | sha256sum | cut -c1-8)" -stdin < "$file")")
  done
  # Nobody yet: an identity no password opens.
  # shellcheck disable=SC2016 # a hash, not a variable
  [ "${#users[@]}" != 0 ] || users=('personne:$apr1$fermeture$/////////////////////.')
  ( IFS=,; printf '%s\n' "${users[*]}" )
}

# Runs docker compose on the monitoring of this server.
#
# @param string $@ Compose arguments
monitoring_compose () {
  local files=(-f monitoring/compose.yaml -f "monitoring/compose.$MONITORING_ROLE.yaml")
  # Overlay of the tests (make monitoring@smoke).
  [ -z "${MONITORING_OVERLAY:-}" ] || files+=(-f "$MONITORING_OVERLAY")
  export MONITORING_USER MONITORING_DATA MONITORING_SECRETS MONITORING_PUSH_USERS="" MONITORING_SMTP_ENABLED=false
  MONITORING_USER="$(id -u):$(id -g)"
  MONITORING_DATA="$(cd "$MONITORING_DATA_DIR" && pwd)"
  MONITORING_SECRETS="$(cd "$MONITORING_SECRETS_DIR" && pwd)"
  if [ "$MONITORING_ROLE" = center ]; then
    MONITORING_PUSH_USERS="$(push_users)"
    ! email_enabled || MONITORING_SMTP_ENABLED=true
  fi
  docker compose --project-directory monitoring "${files[@]}" "$@"
}

# Starts the monitoring, or applies what changed. The configuration files are
# mounted: Compose does not see them change, hence the restart.
start_monitoring () {
  [ "$MONITORING_ROLE" != center ] || write_generated_files
  run monitoring_compose up -d --remove-orphans
}

# Calls Grafana's API as its administrator, from inside its container: the
# password never leaves it.
#
# @param string $1 Method
# @param string $2 Path, e.g. /api/health
# @param string $3 Body (JSON), may be empty
grafana_api () {
  # shellcheck disable=SC2016 # expanded in the container
  docker exec "$MONITORING_PROJECT-grafana" sh -c '
    printf "user = \"admin:%s\"\n" "$(cat /run/secrets/grafana-admin-password)" \
      | curl -sS -m 20 -K - -X "$1" -H "Content-Type: application/json" ${3:+--data-raw "$3"} --fail-with-body "http://localhost:3000$2"' \
    sh "$1" "$2" "${3:-}"
}

# Runs a query on Prometheus, and prints its value(s), one per line:
# {labels} => value.
#
# @param string $1 PromQL
prometheus_query () {
  docker exec "$MONITORING_PROJECT-prometheus" promtool query instant http://localhost:9090 "$1"
}
