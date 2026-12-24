#!/usr/bin/env bash
# Tries the whole monitoring on this machine, a PC or the CI, away from
# everything else: a center and an agent, a reverse proxy, a mail server, a
# receiver of calls and two made-up clients, in Docker projects of their own
# (monitoring-smoke*), with waiting times cut down (measures every 10 s,
# alerts at once). Checks that measures, logs, sites, alerts, e-mails and
# calls arrive and end, and that nothing opens without an identity. Then
# removes what it created, by name, and nothing else. Two to four minutes.
#
# On Windows, the disk of the server and the processor and memory of the
# containers cannot be read (Docker Desktop): checked on Linux only.
#
# @usage make monitoring@smoke [KEEP=1]
#   (KEEP: leaves everything running, to look at; run again to remove)
set -euo pipefail
cd "$(dirname "$0")/../../.."

# Its own settings: those of this server's .env never apply.
P=monitoring-smoke
WORK=.smoke
export MONITORING_PROJECT=$P MONITORING_ROLE=center MONITORING_SERVER=centre.smoke.test
export MONITORING_GRAFANA_HOST=grafana.smoke.test MONITORING_PUSH_HOST=push.smoke.test
export MONITORING_SMTP_NETWORK=$P-smtp MONITORING_SMTP_HOST=mail.smoke.test:1025 MONITORING_SMTP_USER=surveillance@smoke.test
export MONITORING_EMAIL=equipe@smoke.test MONITORING_WEBHOOK_URL=http://$P-hook:8080/webhooks/grafana
export MONITORING_SITES="" MONITORING_CROWDSEC=$P-none MONITORING_GROUP_INTERVAL=10s
export MONITORING_DATA_DIR=$WORK/center/data MONITORING_SECRETS_DIR=$WORK/center/secrets
export MONITORING_OVERLAY=$WORK/center.yaml INSTANCE_STOPPED_DIR=$WORK/center/stopped
# The backups (smoke-backups.sh): absolute, as restic keeps the paths.
export BACKUP_SOURCE="$PWD/$WORK/center" SUITECRM_DIR="$PWD/$WORK/center/suitecrm" BACKUP_ENVIRONMENTS=prod
export BACKUP_DIR="$PWD/$WORK/center/backups" BACKUP_REPOSITORY="$PWD/$WORK/center/backups/restic" BACKUP_SECRETS=$WORK/backups/secrets
export BACKUP_PASSWORD_FILE=$BACKUP_SECRETS/restic-password BACKUP_DUMP_DIR=$WORK/center/dumps BACKUP_CACHE_DIR=$WORK/backups/cache
export BACKUP_PING_FILE=$BACKUP_SECRETS/none STANDBY_PING_FILE=$BACKUP_SECRETS/none BACKUP_MARKS_DIR=$WORK/center/data/marks
export STANDBY_SECRETS_DIR=$BACKUP_SECRETS/standby STANDBY_STATE_DIR=$WORK/backups/standby STANDBY=on STANDBY_HOST="" STANDBY_EVERY=60
export STANDBY_NAME=smoke STANDBY_RECEIVE_DIR=/copies SMOKE_SFTP=$P-sftp
. "$(dirname "$0")/lib.sh"
command -v openssl >/dev/null || die "monitoring@smoke : openssl introuvable"

root="$(pwd -W 2>/dev/null || pwd)"
linux=0
[ "$(uname -s)" != Linux ] || linux=1

# Runs a monitoring script as the other server.
as_agent () {
  MONITORING_PROJECT=$P-agent MONITORING_ROLE=agent MONITORING_SERVER=agent.smoke.test \
  MONITORING_DATA_DIR=$WORK/agent/data MONITORING_SECRETS_DIR=$WORK/agent/secrets \
  MONITORING_OVERLAY=$WORK/agent.yaml SUITECRM_DIR=$WORK/agent/suitecrm INSTANCE_STOPPED_DIR=$WORK/agent/stopped "$@"
}

# Removes the containers, networks and files of the trial, by their names.
clean () {
  local project
  for project in $P-agent $P; do
    docker compose -p "$project" down --volumes --remove-orphans >/dev/null 2>&1 || true
  done
  docker rm -f $P-traefik $P-traefik-docker $P-mail $P-hook $P-sftp smoke-acme-app smoke-beta-app demo-smoke-app >/dev/null 2>&1 || true
  docker network rm $P-proxy $P-smtp >/dev/null 2>&1 || true
  # On Linux, what restic wrote belongs to root.
  if [ "$linux" = 1 ] && [ -d "$WORK/center/backups" ]; then
    docker run --rm -v "$PWD/$WORK:/work" "$FIREWALL_TEST_IMAGE" rm -rf /work/center/backups /work/backups || true
  fi
  rm -rf "$WORK"
}

collecting=""
# shellcheck disable=SC2329 # called by the trap
finish () {
  local status=$1
  [ -z "$collecting" ] || kill "$collecting" 2>/dev/null || true
  if [ "$status" != 0 ]; then
    printf '\n  Journaux du centre et de l'"'"'agent :\n'
    docker logs --tail 15 $P-grafana 2>&1 | cut -c1-300 || true
    docker logs --tail 15 $P-alloy 2>&1 | cut -c1-300 || true
    docker logs --tail 15 $P-agent-alloy 2>&1 | cut -c1-300 || true
  fi
  if [ "${KEEP:-}" = 1 ]; then
    info "Laissé en marche (KEEP=1). Le retirer : make monitoring@smoke, ou docker rm par nom ($P-*)."
  else
    clean
  fi
}
clean
trap 'finish $?' EXIT

# ------------------------------------------------------------- the decor

mkdir -p $WORK/{center,agent}/suitecrm $WORK/conf $WORK/www
( umask 077 && mkdir -p $WORK/{center,agent}/secrets )
printf 'ok\n' > $WORK/www/index.html
MSYS_NO_PATHCONV=1 openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=smoke.test \
  -addext "subjectAltName=DNS:*.smoke.test" -keyout $WORK/conf/key.pem -out $WORK/conf/cert.pem 2>/dev/null
chmod 644 $WORK/conf/key.pem
cat > $WORK/conf/tls.yml <<YAML
tls:
  stores:
    default:
      defaultCertificate: { certFile: /conf/cert.pem, keyFile: /conf/key.pem }
YAML
# The same configuration, in a hurry; the certificate, valid 30 days, alerts.
sed -e 's/scrape_interval = "1m"/scrape_interval = "10s"/' -e 's/scrape_timeout  = "15s"/scrape_timeout  = "8s"/' \
    -e 's/refresh_interval = "\(1m\|30s\)"/refresh_interval = "5s"/' monitoring/alloy/common.alloy > $WORK/conf/common.alloy
sed -e 's/^    interval: 1m/    interval: 10s/' -e 's/^        for: .*/        for: 0s/' -e 's/type: lt, params: \[14\]/type: lt, params: [40]/' \
    monitoring/grafana/provisioning/alerting/rules.yaml > $WORK/conf/rules.yaml
sed -e 's/evaluation_interval: 30s/evaluation_interval: 5s/' monitoring/prometheus/prometheus.yml > $WORK/conf/prometheus.yml
cat > $WORK/conf/hook.sh <<'HOOK'
# Answers 200 and prints what it receives.
length=0
while read -r line; do
  line="$(printf '%s' "$line" | tr -d '\r')"
  [ -n "$line" ] || break
  case $line in
    [Cc]ontent-[Ll]ength:*) length="${line#*: }" ;;
    [Aa]uthorization:*) printf 'HEADER %s\n' "$line" >&2 ;;
  esac
done
head -c "$length" >&2
printf '\n' >&2
printf 'HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'
HOOK
for role in center agent; do
  cat > $WORK/$role.yaml <<YAML
services:
  alloy:
    environment:
      SSL_CERT_FILE: /conf/cert.pem
    volumes:
      - $root/$WORK/conf/common.alloy:/etc/monitoring/alloy/common.alloy:ro
      - $root/$WORK/conf/cert.pem:/conf/cert.pem:ro
    networks: [proxy]
    labels: [monitoring.smoke=1]
networks:
  proxy: { name: $P-proxy, external: true }
YAML
done
sed -i "s|^networks:|  grafana:\n    labels: [monitoring.smoke=1]\n    volumes:\n      - $root/$WORK/conf/rules.yaml:/etc/grafana/provisioning/alerting/rules.yaml:ro\n      - $root/$WORK/conf/cert.pem:/etc/ssl/certs/ca-certificates.crt:ro\n  prometheus:\n    volumes:\n      - $root/$WORK/conf/prometheus.yml:/etc/prometheus/prometheus.yml:ro\nnetworks:|" $WORK/center.yaml

# On Windows, a database in a shared folder is far too slow: in memory there.
# On Linux, the real folders, with their real rights.
if [ "$linux" = 0 ]; then
  for folder in grafana:/var/lib/grafana prometheus:/prometheus loki:/loki; do
    memory="      - { type: tmpfs, target: ${folder#*:}, tmpfs: { mode: 0o1777 } }"
    if grep -q "^  ${folder%%:*}:" $WORK/center.yaml; then
      sed -i "/^  ${folder%%:*}:/,/volumes:/ s|^    volumes:|&\n$memory|" $WORK/center.yaml
    else
      sed -i "s|^networks:|  ${folder%%:*}:\n    volumes:\n$memory\n&|" $WORK/center.yaml
    fi
  done
fi

docker network create $P-proxy >/dev/null
docker network create $P-smtp >/dev/null
export MSYS_NO_PATHCONV=1
docker run -d --name $P-traefik-docker --network $P-proxy -e CONTAINERS=1 -e NETWORKS=1 -e POST=0 \
  -v /var/run/docker.sock:/var/run/docker.sock:ro tecnativa/docker-socket-proxy:v0.5.0 >/dev/null
docker run -d --name $P-traefik --network $P-proxy \
  --network-alias grafana.smoke.test --network-alias push.smoke.test --network-alias acme.smoke.test --network-alias beta.smoke.test \
  -v "$root/$WORK/conf:/conf:ro" traefik:v3.7 \
  --entrypoints.websecure.address=:443 --entrypoints.websecure.http.tls=true \
  --providers.docker.endpoint=tcp://$P-traefik-docker:2375 --providers.docker.exposedByDefault=false \
  --providers.docker.network=$P-proxy "--providers.docker.constraints=Label(\`monitoring.smoke\`, \`1\`)" \
  --providers.file.filename=/conf/tls.yml >/dev/null
docker run -d --name $P-mail --network $P-smtp --network-alias mail.smoke.test -v "$root/$WORK/conf:/conf:ro" \
  -e MP_SMTP_AUTH_ACCEPT_ANY=1 -e MP_SMTP_TLS_CERT=/conf/cert.pem -e MP_SMTP_TLS_KEY=/conf/key.pem axllent/mailpit:v1.34.1 >/dev/null
docker run -d --name $P-hook --network $P-smtp -v "$root/$WORK/conf/hook.sh:/hook.sh:ro" "$FIREWALL_TEST_IMAGE" \
  nc -lk -p 8080 -e sh /hook.sh >/dev/null

# A made-up instance: its directory, and a web server with the labels its
# real container would have.
#
# @param string $1 Instance
# @param string $2 Overlay (prod, demo)
# @param string $3 Address
# @param string $4 Server (center, agent)
fake_instance () {
  mkdir -p "$WORK/$4/suitecrm/$1"
  touch "$WORK/$4/suitecrm/$1/compose.yaml" "$WORK/$4/suitecrm/$1/compose.$2.yaml"
  docker run -d --name "$1-app" --network $P-proxy -v "$root/$WORK/www:/www:ro" \
    -l traefik.enable=true -l monitoring.smoke=1 \
    -l "traefik.http.routers.$1.rule=Host(\`$3\`)" -l "traefik.http.routers.$1.entrypoints=websecure" \
    -l "traefik.http.services.$1.loadbalancer.server.port=80" \
    -l "com.docker.compose.project.working_dir=/srv/suitecrm/$1" \
    -l "com.docker.compose.project.config_files=/srv/suitecrm/$1/compose.yaml,/srv/suitecrm/$1/compose.$2.yaml" \
    "$FIREWALL_TEST_IMAGE" sh -c "echo 'bonjour de $1'; exec httpd -f -vv -p 80 -h /www" >/dev/null
}
fake_instance smoke-acme prod acme.smoke.test center
fake_instance smoke-beta prod beta.smoke.test agent
fake_instance demo-smoke demo demo.smoke.test center

# ------------------------------------------------- the center, then the agent

for command in update agent; do
  if refusal="$(MONITORING_PUSH_HOST=Grafana.smoke.test SERVER=agent.smoke.test "$SCRIPTS/monitoring/$command.sh" 2>&1)" \
    || ! grep -q "ont la même adresse" <<< "$refusal"; then
    die "monitoring@smoke : ✘ $command accepte la même adresse pour Grafana et les envois"
  fi
done
info "✔ même adresse pour Grafana et les envois : refusée"

prepare_monitoring_directories
printf 'admin-smoke' > "$MONITORING_SECRETS_DIR/grafana-admin-password"
printf 'mail-smoke' > "$MONITORING_SECRETS_DIR/smtp-password"
printf 'secret-smoke' > "$MONITORING_SECRETS_DIR/webhook-secret"
"$SCRIPTS/monitoring/collect.sh"
SERVER=agent.smoke.test "$SCRIPTS/monitoring/agent.sh" >/dev/null 2>&1 || die "monitoring@smoke : le centre ne démarre pas"
# shellcheck disable=SC2016 # read by the other bash
as_agent bash -c '. "$0"; prepare_monitoring_directories; cp "$1" "$MONITORING_SECRETS_DIR/push-password"; "$SCRIPTS/monitoring/collect.sh"; start_monitoring' \
  "$SCRIPTS/monitoring/lib.sh" "$MONITORING_AGENTS_DIR/agent.smoke.test" >/dev/null 2>&1 || die "monitoring@smoke : l'agent ne démarre pas"
# Meanwhile, the backups: their own work folder, and their own log.
"$SCRIPTS/monitoring/smoke-backups.sh" > $WORK/backups.log 2>&1 &
backups=$!
# In place of the timers.
( while :; do "$SCRIPTS/monitoring/collect.sh"; as_agent "$SCRIPTS/monitoring/collect.sh"; sleep 5; done ) >/dev/null 2>&1 &
collecting=$!

# Waits until a check passes, a minute at most.
#
# @param string $1 What is checked
# @param string $@ Command, true when it passes
expect () {
  local what="$1"
  shift
  for _ in $(seq 30); do
    if "$@" >/dev/null 2>&1; then info "✔ $what"; return 0; fi
    sleep 2
  done
  die "monitoring@smoke : ✘ $what"
}
# Whether a PromQL query answers something.
measured () { [ -n "$(prometheus_query "$1")" ]; }
# Whether Loki has lines.
logged () { docker exec $P-grafana curl -fsSG http://loki:3100/loki/api/v1/query_range --data-urlencode "query=$1" | grep -q '"values"'; }
# HTTP code of an address of the reverse proxy.
code_is () { [ "$(docker exec $P-grafana curl -sk --connect-to "::$P-traefik:443" -o /dev/null -w '%{http_code}' "${@:2}")" = "$1" ]; }
mailed () { docker exec $P-mail wget -qO- "http://localhost:8025/api/v1/messages" | grep -q "\"Subject\":\"$1"; }
called () { docker logs $P-hook 2>&1 | grep -q "$1"; }
alerting () { grafana_api GET '/api/alertmanager/grafana/api/v2/alerts?active=true' | grep -q "\"rule\":\"$1\""; }
not () { ! "$@"; }

expect "Grafana répond" grafana_api GET /api/health
expect "Grafana : seuls les modules de Prometheus et de Loki tournent" test "$(docker exec $P-grafana ps -o args | grep -c '/gpx_')" = 2
expect "mesures du centre" measured 'monitoring:server_up{server="centre.smoke.test"} == 1'
expect "mesures de l'agent, par HTTPS avec son identifiant" measured 'monitoring:server_up{server="agent.smoke.test"} == 1'
expect "processeur et mémoire des serveurs" measured 'count(monitoring:server_cpu:ratio and on (server) monitoring:server_memory:ratio) == 2'
expect "site du centre, avec ses étiquettes" measured 'monitoring:site_up{server="centre.smoke.test",client="smoke-acme",environment="prod",site="acme.smoke.test"} == 1'
expect "site de l'agent" measured 'monitoring:site_up{server="agent.smoke.test",client="smoke-beta",environment="prod"} == 1'
expect "certificat et temps de réponse" measured 'monitoring:site_certificate:days > 20 and monitoring:site_duration:seconds > 0'
expect "une démo n'est pas testée" not measured 'monitoring:site_up{client="demo-smoke"}'
expect "état des conteneurs" measured 'server_container_restarts_total{container="demo-smoke-app",client="demo-smoke",environment="demo"} == 0'
if [ "$linux" = 1 ]; then
  expect "disque des serveurs" measured 'count(monitoring:server_disk:ratio > 0) == 2'
  expect "mémoire et processeur des conteneurs" measured "server_container_memory_bytes{container=\"$P-grafana\"} > 1e7 and on (container) monitoring:container_cpu:cores > 0"
  expect "limite de mémoire des conteneurs" measured "server_container_memory_limit_bytes{container=\"$P-grafana\"} == 838860800"
  expect "mémoire des conteneurs, comparée à leur limite" measured "monitoring:container_memory:ratio{container=\"$P-grafana\"} > 0.05 < 1"
fi
expect "journaux du centre" logged '{server="centre.smoke.test",client="smoke-acme",environment="prod"} |= "bonjour"'
expect "journaux de l'agent" logged '{server="agent.smoke.test",container="smoke-beta-app"} |= "bonjour"'

wait "$backups" || { cat $WORK/backups.log; exit 1; }
cat $WORK/backups.log
expect "sauvegardes dans Prometheus" measured 'count(server_backup_timestamp_seconds{server="centre.smoke.test",client="smoke-acme",environment="prod",type=~"nightly|pre-deploy"}) >= 2'
expect "copie de secours dans Prometheus" measured 'server_standby_timestamp_seconds{server="centre.smoke.test",client="smoke-acme",kept_on!=""} > 1e9'
expect "date de la dernière lecture dans Prometheus" measured 'time() - server_backup_read_timestamp_seconds{server="centre.smoke.test"} < 600'

expect "envoi refusé sans identifiant (mesures)" code_is 401 -X POST https://push.smoke.test/api/v1/metrics/write
expect "envoi refusé sans identifiant (journaux)" code_is 401 -X POST https://push.smoke.test/loki/api/v1/push
expect "envoi refusé avec un faux mot de passe" code_is 401 -u agent.smoke.test:faux -X POST https://push.smoke.test/loki/api/v1/push
expect "rien à lire par la porte des agents" code_is 404 -u "agent.smoke.test:$(cat "$MONITORING_AGENTS_DIR/agent.smoke.test")" "https://push.smoke.test/loki/api/v1/query?query=x"
expect "Grafana demande un compte" code_is 401 https://grafana.smoke.test/api/search

"$SCRIPTS/monitoring/token.sh" >/dev/null
token="$(cat "$MONITORING_SECRETS_DIR/suite-manager-token")"
expect "jeton du Suite Manager : lit les mesures" code_is 200 -H "Authorization: Bearer $token" "https://grafana.smoke.test/api/datasources/proxy/uid/prometheus/api/v1/query?query=monitoring:server_up"
expect "jeton du Suite Manager : lit les alertes" code_is 200 -H "Authorization: Bearer $token" "https://grafana.smoke.test/api/alertmanager/grafana/api/v2/alerts"
expect "jeton du Suite Manager : ne change rien" code_is 403 -H "Authorization: Bearer $token" -X POST -H 'Content-Type: application/json' -d '{"name":"x"}' https://grafana.smoke.test/api/serviceaccounts
expect "trois tableaux de bord" test "$(grafana_api GET '/api/search?type=dash-db' | grep -oE '"uid":"(vue-d-ensemble|un-serveur|journaux)"' | sort -u | wc -l)" = 3

expect "e-mail : certificat, avec sa valeur" mailed "Attention : Le certificat de acme.smoke.test expire dans [0-9][0-9]* jours"

# A site falls, a false alert goes out; both end.
docker stop -t 1 smoke-acme-app >/dev/null
printf 'monitoring_test_alert 1\n' > $WORK/agent/data/state/test.prom
expect "alerte : site injoignable" alerting site-down
expect "e-mail : site injoignable" mailed "Critique : acme.smoke.test ne répond plus"
expect "appel du Suite Manager, avec le secret" called 'HEADER Authorization: Bearer secret-smoke'
expect "appel du Suite Manager : site injoignable" called '"rule":"site-down"'
expect "fausse alerte depuis l'agent" mailed "Critique : Essai de la surveillance depuis agent.smoke.test"
docker start smoke-acme-app >/dev/null
rm -f $WORK/agent/data/state/test.prom
expect "e-mail : site rétabli" mailed "Rétabli : Site injoignable, acme.smoke.test"
expect "appel du Suite Manager : rétabli" called '"status":"resolved"'

# Stopped on purpose, then revoked.
mkdir -p "$INSTANCE_STOPPED_DIR" && touch "$INSTANCE_STOPPED_DIR/smoke-acme"
docker stop -t 1 smoke-acme-app >/dev/null
expect "instance arrêtée exprès : plus testée" not grep -q acme.smoke.test "$MONITORING_DATA_DIR/state/sites.json"
SERVER=agent.smoke.test REVOKE=1 "$SCRIPTS/monitoring/agent.sh" >/dev/null 2>&1
expect "serveur révoqué : refusé" code_is 401 -u "agent.smoke.test:$(cat $WORK/agent/secrets/push-password)" -X POST https://push.smoke.test/loki/api/v1/push
printf '\n'
run docker stats --no-stream --format 'table {{.Name}}\t{{.MemUsage}}' $P-grafana $P-prometheus $P-loki $P-alloy $P-socket-proxy $P-agent-alloy
info "Surveillance essayée de bout en bout : tout passe."
