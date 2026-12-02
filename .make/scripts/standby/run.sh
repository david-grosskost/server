#!/usr/bin/env bash
# Copies the prod SuiteCRM instances of this server that are due to their
# standby server (make standby@init): dumps the database of each, then saves
# its directory and dump into this server's restic repository there, tagged
# with the instance's name. A failover restores its latest copy.
#
# Only the prod instances that run (a stopped one is not in service): a demo
# is recreated, a staging is not urgent. Each
# one follows the settings of this server (.env), or those of the .env of
# its directory (its project's): STANDBY (on, off), STANDBY_HOST,
# STANDBY_EVERY (minutes, a multiple of 15). It is due when its last copy is
# older than STANDBY_EVERY (data/standby/<instance>.last). The raw database
# files and the caches are left out, as in the nightly backup.
#
# Kept, per instance: the last STANDBY_KEEP_LAST copies, then one per hour
# (STANDBY_KEEP_HOURLY), then one per day (STANDBY_KEEP_DAILY); the old ones
# are removed by the first run after 4 a.m. only (pruning over SFTP is slow).
#
# Run every 15 minutes by the systemd timer (make standby@schedule). Signals
# Healthchecks.io (make standby@alert): no signal for two hours, or a
# failure, sends the alert. An instance that fails does not stop the others.
#
# @usage make standby@run [STANDBY_FORCE=1] (STANDBY_FORCE: every instance now)
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

umask 002
mkdir -p "$BACKUP_DUMP_DIR"
[ -w "$BACKUP_DUMP_DIR" ] \
  || die "standby@run : $BACKUP_DUMP_DIR non modifiable par $(id -un) → make backup@init"

if [ -f "$STANDBY_PING_FILE" ]; then
  log="$(mktemp)"
  exec > >(tee "$log") 2>&1
  # shellcheck disable=SC2329 # called by the trap
  on_exit () {
    local status=$1
    if [ "$status" = 0 ]; then
      healthcheck_ping "$STANDBY_PING_FILE" "" "$(tail -n 5 "$log")"
    else
      healthcheck_ping "$STANDBY_PING_FILE" /fail "Échec (code $status) :
$(tail -n 30 "$log")"
    fi
    rm -f "$log"
  }
  trap 'on_exit $?' EXIT
  healthcheck_ping "$STANDBY_PING_FILE" /start ""
fi

started="$(date +%s)"
printf '\n  Copies de secours (%s)\n\n' "$(date '+%F %T')"
mkdir -p "$STANDBY_STATE_DIR"

failed=0 copied=() hosts=" "
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  [ "$(instance_environment "$dir")" = prod ] || continue
  instance="${dir##*/}"

  on="" host="" every=""
  while IFS='=' read -r key value; do
    case $key in
      STANDBY) on="$value" ;;
      STANDBY_HOST) host="$value" ;;
      STANDBY_EVERY) every="$value" ;;
    esac
  done < <(standby_settings "$dir")
  if [ "$on" = off ]; then
    info "$instance : pas de copie (STANDBY=off)."
    continue
  fi
  if [ "$on" != on ] || [ -z "$host" ] || ! [[ $every =~ ^[0-9]+$ ]] || [ "$every" -lt 15 ] || [ $((every % 15)) != 0 ]; then
    info "⚠ $instance : réglage invalide (STANDBY=$on, STANDBY_HOST=${host:-vide}, STANDBY_EVERY=$every : 15, 30, 60…)"
    failed=1
    continue
  fi

  # Due: never copied, or the last copy is older than its interval (less 5
  # minutes: the timer drifts a little).
  state="$STANDBY_STATE_DIR/$instance.last"
  if [ "${STANDBY_FORCE:-}" != 1 ] && [ -f "$state" ] \
      && [ $(( started - $(cat "$state") )) -lt $(( every * 60 - 300 )) ]; then
    continue
  fi

  # A stopped prod is not in service (e.g. the old copy on a server back
  # after a failover): copying it would only bury the good copies.
  running="$(docker ps --format '{{.Names}}')"
  if ! grep -qx "$instance-app" <<< "$running"; then
    info "$instance arrêtée sur ce serveur : pas de copie."
    continue
  fi
  if ! grep -qx "$instance-db" <<< "$running"; then
    info "⚠ $instance : base $instance-db arrêtée, copie impossible."
    failed=1
    continue
  fi
  dump_database "$instance-db"
  paths=("$dir" "$PWD/$BACKUP_DUMP_DIR/$instance-db.sql.gz")
  info "$instance → $host (toutes les $every min)"
  if restic_standby_run "$host" backup "${paths[@]}" \
      --tag standby --tag "$instance" \
      --exclude "$BACKUP_SOURCE/**/data/db/*" \
      --exclude "$BACKUP_SOURCE/**/data/app/cache/*" \
      --exclude "$BACKUP_SOURCE/**/data/app/public/legacy/cache/*" \
      --exclude-caches; then
    printf '%s\n' "$started" > "$state"
    copied+=("$instance")
    hosts+="$host "
  else
    info "⚠ $instance : copie vers $host en échec."
    failed=1
  fi
done

# Once a day, after 4 a.m.: the old copies go, on every server copied to.
if [ "$(date +%H)" = 04 ] && [ "$(date +%M)" -lt 15 ] || [ "${STANDBY_MAINTENANCE:-}" = 1 ]; then
  for host in $hosts; do
    restic_standby_run "$host" forget --prune --group-by host,tags \
      --keep-last "$STANDBY_KEEP_LAST" \
      --keep-hourly "$STANDBY_KEEP_HOURLY" \
      --keep-daily "$STANDBY_KEEP_DAILY" || failed=1
  done
fi

if [ "${#copied[@]}" = 0 ]; then
  info "Aucune copie à faire maintenant."
else
  info "Copiées : ${copied[*]} (en $(( $(date +%s) - started )) s)."
fi
exit "$failed"
