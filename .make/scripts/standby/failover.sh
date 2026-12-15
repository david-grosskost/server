#!/usr/bin/env bash
# On the standby server: starts here a prod of a server that is down, from
# its latest copy (or SNAPSHOT), then points its address here. Manual: run
# by a person who decided the failover. See docs/secours.md.
#
# 1. Checks: the copies of FROM and their password are here, the instance
#    does not run here, the key of the DNS is set (make dns@credentials).
# 2. Restores the instance and its dump into BACKUP_RESTORE_DIR: nothing in
#    place is touched if the copy is incomplete. An older directory of the
#    instance here is moved aside (<instance>.before-failover-<date>).
# 3. Puts it in place for the deploy user, starts the database (empty),
#    imports the dump, starts the rest (image pulled if make standby@prepare
#    has not), and waits until it is healthy.
# 4. Checks it answers here, points its address here (make dns@point, one
#    minute of life), and says what to do on the server that was down.
#
# Asks to type the instance name to confirm, and for sudo.
#
# @usage make standby@failover FROM=vps-hostinger INSTANCE=cyclo-simon [SNAPSHOT=<id>]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

from="${FROM:-}" INSTANCE="${INSTANCE:-}" SNAPSHOT="${SNAPSHOT:-latest}"
[[ $INSTANCE =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "standby@failover : INSTANCE=<instance> (ex. INSTANCE=cyclo-simon)"
[[ $SNAPSHOT =~ ^[a-z0-9]+$ ]] || die "standby@failover : SNAPSHOT invalide : $SNAPSHOT"
[ -n "$from" ] || die "standby@failover : FROM=<serveur en panne> (ex. FROM=vps-hostinger)"
use_standby_copies "$from"
[ -f "$DNS_CREDENTIALS_FILE" ] || die "standby@failover : clé DNS absente → make dns@credentials"
id deploy >/dev/null 2>&1 || die "standby@failover : utilisateur deploy absent sur ce serveur"
if docker ps --format '{{.Names}}' | grep -qx "$INSTANCE-app"; then
  die "standby@failover : $INSTANCE tourne déjà sur ce serveur, rien n'a été modifié"
fi

instance_dir="$SUITECRM_DIR/$INSTANCE"
# The dump, where the sending server wrote it (same layout as here).
dump="$PWD/$BACKUP_DUMP_DIR/$INSTANCE-db.sql.gz"
stamp="$(date +%Y%m%d-%H%M%S)"
staging="$BACKUP_RESTORE_DIR/failover-$INSTANCE-$stamp"
aside="$instance_dir.before-failover-$stamp"

# The copy that will be used, shown before confirming.
snapshot_line="$(restic_run --no-lock snapshots --tag "$INSTANCE" --latest 1 2>/dev/null | grep -E '^[0-9a-f]{8} ' | tail -n 1 || true)"
[ -n "$snapshot_line" ] || die "standby@failover : aucune copie de $INSTANCE venant de $from"
cat <<MSG

  Bascule de $INSTANCE (serveur en panne : $from) sur ce serveur ($STANDBY_NAME).
  Copie utilisée : $([ "$SNAPSHOT" = latest ] && printf 'la dernière, ' ; printf '%s' "$snapshot_line")
  Ce qui a été saisi sur $from après cette copie ne sera pas là.

MSG
read -r -p "  Pour confirmer, tape le nom de l'instance ($INSTANCE) : " answer
[ "$answer" = "$INSTANCE" ] || die "standby@failover : annulé"
started="$(date +%s)"

# 2. Restore into the staging directory, check, move an older copy aside.
sudo mkdir -p "$staging"
RESTIC_DOCKER_ARGS=(-v "$staging:/restore")
if [ "$SNAPSHOT" = latest ]; then
  restic_run --no-lock restore latest --tag "$INSTANCE" --target /restore \
    --include "$instance_dir" --include "$dump"
else
  restic_run --no-lock restore "$SNAPSHOT" --target /restore \
    --include "$instance_dir" --include "$dump"
fi
RESTIC_DOCKER_ARGS=()
restored_dir="$staging$instance_dir"
restored_dump="$staging$dump"
sudo test -f "$restored_dir/.env.local" \
  || die "standby@failover : $INSTANCE incomplet dans la copie (pas de .env.local), rien n'a été modifié"
sudo test -f "$restored_dump" \
  || die "standby@failover : pas de dump de la base dans la copie, rien n'a été modifié"
if [ -e "$instance_dir" ]; then
  run sudo docker compose -p "$INSTANCE" down
  run sudo mv "$instance_dir" "$aside"
fi

# 3. In place, for the deploy user of this server (its uid may differ from
# the other server's); data/app and data/db keep the containers' users.
sudo mkdir -p "$SUITECRM_DIR"
run sudo mv "$restored_dir" "$instance_dir"
sudo find "$instance_dir" -mindepth 1 -maxdepth 1 ! -name data -exec chown -R deploy:deploy {} +
sudo chown deploy:deploy "$instance_dir" "$instance_dir/data"
app_env="$(sudo sed -n 's/^APP_ENV=//p' "$instance_dir/.env.local" | tail -n 1)"
app_host="$(sudo sed -n 's/^APP_HOST=//p' "$instance_dir/.env.local" | tail -n 1)"
[ "$app_env" = prod ] || die "standby@failover : $INSTANCE n'est pas une prod (APP_ENV=$app_env)"
[[ $app_host =~ ^[a-z0-9.-]+$ ]] || die "standby@failover : APP_HOST absent ou invalide dans .env.local"

# Docker Compose on the instance, with its env files and overlay.
#
# @param string $@ docker compose arguments
instance_compose () {
  # Network shared by the bases and db-manager (devkit 0.37+, compose.yaml).
  sudo docker network inspect databases >/dev/null 2>&1 \
    || run sudo docker network create databases >/dev/null
  run sudo docker compose --project-directory "$instance_dir" \
    --env-file "$instance_dir/.env" --env-file "$instance_dir/.env.local" \
    -f "$instance_dir/compose.yaml" -f "$instance_dir/compose.$app_env.yaml" "$@"
}

instance_compose up -d --wait db
info "Import de la base de $INSTANCE"
# Single quotes: expanded inside the container, not here.
# shellcheck disable=SC2016
sudo gzip -dc "$restored_dump" \
  | sudo docker exec -i "$INSTANCE-db" sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb -uroot'
instance_compose up -d --wait --wait-timeout 300
run sudo rm -rf "$staging"

# 4. Answers here? Then the address follows.
ip="$(server_ip)"
code="$(curl -s -o /dev/null -w '%{http_code}' -m 30 --resolve "$app_host:443:$ip" "https://$app_host/" || true)"
case $code in
  2??|3??) info "$INSTANCE répond sur ce serveur (HTTP $code)." ;;
  *) die "standby@failover : $INSTANCE ne répond pas ici (HTTP ${code:-aucune réponse}) ; adresse inchangée. Instance démarrée dans $instance_dir : à examiner." ;;
esac
NAME="$app_host" IP="$ip" "$(dirname "$0")/../dns/point.sh"

cat <<MSG

  $INSTANCE tourne sur $STANDBY_NAME depuis la copie de $from ($(( $(date +%s) - started )) s).
  https://$app_host y mène d'ici une minute.$([ -e "$aside" ] && printf '\n  Ancien dossier de %s ici, mis de côté : %s' "$INSTANCE" "$aside")

  Sur $from, si $INSTANCE y tourne encore ou quand ce serveur repart, AVANT TOUT :
  l'arrêter (sinon ses tâches planifiées tournent aussi, e-mails compris) :
    cd /srv/server && make instance@stop INSTANCE=$INSTANCE

  GitHub déploie $INSTANCE sur le serveur de DEPLOY_HOST (environnement production
  de son dépôt) : si ce n'est pas $STANDBY_NAME, aucun déploiement avant le retour
  de $INSTANCE sur ce serveur-là (docs/secours.md, « Revenir sur le serveur d'origine »).
  Les utilisateurs se reconnectent (sessions perdues) ; un navigateur peut garder
  l'ancienne adresse quelques minutes (Chrome : le redémarrer).

MSG
