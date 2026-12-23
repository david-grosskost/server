#!/usr/bin/env bash
# The backups' part of make monitoring@smoke, which runs it with its own
# settings (a made-up server, in .smoke/) and removes everything afterwards:
# real backups and a real standby copy of made-up prods, by the real
# commands (backup@run, standby@run), then what monitoring@backups makes of
# them. Also that a backup succeeds when its mark cannot be written, and
# without the monitoring.
#
# Only docker ps and docker exec are made up (a database that dumps two
# lines): the containers of this machine are never seen nor dumped.
#
# @usage .make/scripts/monitoring/smoke-backups.sh   (from smoke.sh only)
set -euo pipefail
. "$(dirname "$0")/lib.sh"
[ -n "${SMOKE_SFTP:-}" ] || die "smoke-backups.sh : lancé par make monitoring@smoke seulement"

work="$(dirname "$BACKUP_SECRETS")"
prom="$MONITORING_DATA_DIR/state/backups.prom"
docker_bin="$(command -v docker)"
mkdir -p "$work/bin" "$BACKUP_SECRETS" "$BACKUP_REPOSITORY" "$SUITECRM_DIR/smoke-gamma" "$BACKUP_DUMP_DIR" "$BACKUP_CACHE_DIR"
touch "$SUITECRM_DIR/smoke-gamma/compose.yaml" "$SUITECRM_DIR/smoke-gamma/compose.prod.yaml"
printf 'STANDBY=off\n' > "$SUITECRM_DIR/smoke-gamma/.env"
cat > "$work/bin/docker" <<SHIM
#!/usr/bin/env bash
case \$1 in
  ps)
    case \$* in
      *\ -q\ *) ;;
      *.Image*) printf 'smoke-acme-db mariadb:11 %s\n' "$SUITECRM_DIR/smoke-acme" ;;
      *) printf 'smoke-acme-app\nsmoke-acme-db\n' ;;
    esac ;;
  exec) printf 'CREATE TABLE a (b int);\n' ;;
  *) exec "$docker_bin" "\$@" ;;
esac
SHIM
# Git Bash's has no -s.
hostname -s >/dev/null 2>&1 || printf '#!/bin/sh\necho smoke\n' > "$work/bin/hostname"
chmod +x "$work/bin/"*
export PATH="$PWD/$work/bin:$PATH"

# Says what passes, or stops with the log of the last command.
#
# @param string $1 What is checked
# @param string $@ Command, true when it passes
check () {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then info "✔ $what"; return 0; fi
  tail -n 30 "$work/log" >&2 || true
  sed 's/^/      /' "$prom" >&2 2>/dev/null || true
  die "monitoring@smoke : ✘ $what"
}
logged_run () { "$@" > "$work/log" 2>&1; }
published () { grep -qE "$1" "$prom"; }
not () { ! "$@"; }
publish () { logged_run "$SCRIPTS/monitoring/backups.sh"; }

# ---------------------------------------------------------------- the backups

( umask 077 && printf 'smoke\n' > "$BACKUP_PASSWORD_FILE" )
restic_run init > "$work/log" 2>&1
check "sauvegarde de nuit" logged_run "$SCRIPTS/backup/run.sh"
check "sauvegarde d'avant déploiement" logged_run env BACKUP_TAG=pre-deploy BACKUP_MAINTENANCE=0 "$SCRIPTS/backup/run.sh"
check "sauvegarde réussie quand le passage ne peut pas être signalé" \
  logged_run env BACKUP_MARKS_DIR="$BACKUP_PASSWORD_FILE/marks" BACKUP_TAG=pre-move BACKUP_MAINTENANCE=0 "$SCRIPTS/backup/run.sh"
check "… et c'est dit" grep -q "passage non signalé" "$work/log"
check "sauvegarde réussie sans la surveillance" \
  logged_run env MONITORING_ROLE= BACKUP_MARKS_DIR="$work/none" BACKUP_TAG=post-move BACKUP_MAINTENANCE=0 "$SCRIPTS/backup/run.sh"
check "… et rien n'est laissé" not test -e "$work/none"
[ "$(uname -s)" != Linux ] || check "passages partagés avec le groupe" test -n "$(find "$BACKUP_MARKS_DIR" -maxdepth 0 -perm -0070)"

# ---------------------------------------------------------- the standby copies

# A standby server: SFTP only matters here. On Windows, the rights of a key
# in a shared folder are too open for ssh: an account without a password.
"$docker_bin" run -d --name "$SMOKE_SFTP" alpine:3.22 sh -c "
  apk add -q openssh && ssh-keygen -q -A && ssh-keygen -q -t ed25519 -N '' -f /key \
  && adduser -D standby-$STANDBY_NAME && passwd -d standby-$STANDBY_NAME \
  && mkdir -p $STANDBY_RECEIVE_DIR/$STANDBY_NAME/restic /home/standby-$STANDBY_NAME/.ssh \
  && cp /key.pub /home/standby-$STANDBY_NAME/.ssh/authorized_keys \
  && chown -R standby-$STANDBY_NAME $STANDBY_RECEIVE_DIR /home/standby-$STANDBY_NAME && touch /ready \
  && exec /usr/sbin/sshd -D -e -o Subsystem='sftp internal-sftp' -o PermitEmptyPasswords=$([ "$(uname -s)" = Linux ] && printf no || printf yes)" >/dev/null
for _ in $(seq 60); do
  "$docker_bin" exec "$SMOKE_SFTP" test -f /ready 2>/dev/null && break
  sleep 1
done
STANDBY_HOST="$("$docker_bin" inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' "$SMOKE_SFTP")"
export STANDBY_HOST
secrets="$STANDBY_SECRETS_DIR/$STANDBY_HOST"
( umask 077
  mkdir -p "$secrets"
  printf 'smoke\n' > "$secrets/password"
  "$docker_bin" exec "$SMOKE_SFTP" cat /key > "$secrets/ssh-key"
  "$docker_bin" exec "$SMOKE_SFTP" cat /etc/ssh/ssh_host_ed25519_key.pub | sed "s/^/$STANDBY_HOST /" > "$secrets/known-hosts" )
sleep 1
restic_standby_run "$STANDBY_HOST" init > "$work/log" 2>&1 || { cat "$work/log" >&2; die "monitoring@smoke : ✘ dépôt de secours"; }
check "copie de secours, par SFTP" logged_run "$SCRIPTS/standby/run.sh"

# -------------------------------------------------------------- what is read

check "lecture des sauvegardes et des copies" publish
check "sauvegarde de nuit, une ligne par prod" test "$(grep -cE '^server_backup_timestamp_seconds\{type="nightly",snapshot="[0-9a-f]{8}",client="smoke-(acme|gamma)",environment="prod"\} [0-9]+$' "$prom")" = 2
check "sauvegarde d'avant déploiement publiée" published '^server_backup_timestamp_seconds\{type="pre-deploy".*client="smoke-acme"'
check "une démo n'y est pas" not published demo-smoke
check "dernier passage et résultat" published '^server_backup_attempt_success\{type="nightly"\} 1$'
check "copie de secours, avec le serveur qui la garde" published "^server_standby_timestamp_seconds\{kept_on=\"$STANDBY_HOST\",snapshot=\"[0-9a-f]{8}\",client=\"smoke-acme\""
check "fréquence des copies" published '^server_standby_interval_seconds\{client="smoke-acme".*\} 3600$'
check "pas de copie, avec la raison" published '^server_standby_disabled\{client="smoke-gamma",environment="prod",reason="off"\} 1$'
check "taille des dépôts" test "$(grep -cE '^server_(backup|standby)_repository_bytes(\{.*\})? [1-9][0-9]*$' "$prom")" = 2

publish
check "rien de nouveau : restic n'est pas relancé" not grep -q restic "$work/log"

# A client who left: the snapshots are made again, with other IDs.
before="$(grep -c 'client="smoke-gamma"' "$prom")"
mv "$SUITECRM_DIR/smoke-gamma" "$work/gone"
check "oubli d'une instance" logged_run "$SCRIPTS/instance/forget.sh" smoke-gamma
check "relecture après l'oubli" publish
check "l'instance oubliée n'y est plus" test "$before" -gt 0 -a "$(grep -c 'client="smoke-gamma"' "$prom")" = 0
check "les autres y sont toujours" published '^server_backup_timestamp_seconds\{type="nightly".*client="smoke-acme"'

# A failure: told, and what was read before stays with its date.
read_at="$(grep '^server_backup_read' "$prom")"
sleep 1
check "sauvegarde en échec : la commande échoue" not logged_run env BACKUP_PASSWORD_FILE="$secrets/none" "$SCRIPTS/backup/run.sh"
mv "$BACKUP_REPOSITORY/config" "$BACKUP_REPOSITORY/config.off" 2>/dev/null \
  || "$docker_bin" run --rm --entrypoint mv -v "$BACKUP_REPOSITORY:/repo" "$RESTIC_IMAGE" /repo/config /repo/config.off
check "dépôt illisible : la lecture le dit" not publish
check "échec publié" published '^server_backup_attempt_success\{type="nightly"\} 0$'
check "ancienne liste gardée, avec sa date" test "$(grep '^server_backup_read' "$prom")" = "$read_at"
"$docker_bin" run --rm --entrypoint mv -v "$BACKUP_REPOSITORY:/repo" "$RESTIC_IMAGE" /repo/config.off /repo/config
check "sauvegarde suivante réussie" logged_run env BACKUP_MAINTENANCE=0 "$SCRIPTS/backup/run.sh"
check "… et relue" publish
