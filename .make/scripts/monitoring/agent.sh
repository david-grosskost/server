#!/usr/bin/env bash
# On the center: makes the identity of another server, which lets it send its
# measures and logs (and nothing else: nothing can be read with it). Its
# password is in secrets/monitoring/agents/<server>. REVOKE=1 withdraws it:
# the server is refused at once, and no longer expected (no alert). A server
# whose password leaked: revoke, then make it again.
#
# @usage make monitoring@agent SERVER=vps-hostinger.david-grosskost.fr [REVOKE=1]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@agent center
require_distinct_addresses monitoring@agent
SERVER="${SERVER:-}"
[[ $SERVER =~ ^[a-z0-9][a-z0-9.-]*$ ]] || die "monitoring@agent : SERVER=<adresse complète> (ex. SERVER=vps-hostinger.$DNS_ZONE)"
[ "$SERVER" != "$MONITORING_SERVER" ] || die "monitoring@agent : $SERVER est le centre lui-même, déjà surveillé"
prepare_monitoring_directories
file="$MONITORING_AGENTS_DIR/$SERVER"

if [ "${REVOKE:-}" = 1 ]; then
  [ -f "$file" ] || die "monitoring@agent : pas d'identifiant pour $SERVER"
  rm -f "$file"
elif [ -s "$file" ]; then
  info "Identifiant de $SERVER déjà créé."
else
  ( umask 077 && openssl rand -hex 32 | tr -d '\r\n' > "$file" )
  info "Identifiant de $SERVER créé."
fi

# The reverse proxy reads the identities in Alloy's labels; Prometheus reads
# the expected servers again.
start_monitoring
docker kill -s HUP "$MONITORING_PROJECT-prometheus" >/dev/null
"$SCRIPTS/monitoring/allow.sh"

if [ "${REVOKE:-}" = 1 ]; then
  info "$SERVER révoqué : ses envois sont refusés, il n'est plus attendu."
  exit 0
fi
cat <<MSG

  Sur $SERVER, lance :

    cd /srv/server && git pull && make monitoring@install

  Rôle : agent. Adresse du serveur : $SERVER.
  Il demande un mot de passe, à copier depuis ce serveur-ci (jamais dans un chat) :

    cat $PWD/$file

MSG
