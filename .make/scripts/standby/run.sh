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
# (STANDBY_KEEP_HOURLY), then one per day (STANDBY_KEEP_DAILY). The old ones
# are removed once a day, by the first run from 4 a.m. (pruning over SFTP is
# slow), on every standby server in use (data/standby/<server>.pruned).
# STANDBY_MAINTENANCE=1: now. See them first: make standby@prune-preview.
#
# One run at a time: during a long one, the scheduled run does nothing (nor
# does systemd start it twice), and one asked for by hand waits.
#
# Run every 15 minutes by the systemd timer (make standby@schedule). Signals
# Healthchecks.io (make standby@alert): no signal for two hours, or a
# failure, sends the alert. An instance that fails does not stop the others.
#
# With INSTANCE, that one only, now, whatever its interval (e.g. just after a
# move): anything that prevents its copy is an error, and Healthchecks.io is
# not told, as this run says nothing of the other instances.
#
# On a server with the monitoring, each copy tried leaves its date and result
# for the Suite Manager (leave_mark, data/backup-marks).
#
# @usage make standby@run [STANDBY_FORCE=1] [STANDBY_MAINTENANCE=1] [INSTANCE=<instance>]
#   (STANDBY_FORCE: every instance now; STANDBY_MAINTENANCE: prune now)
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

only="${INSTANCE:-}"
if [ -n "$only" ]; then
  [[ $only =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "standby@run : INSTANCE invalide : « $only »"
  [ -f "$SUITECRM_DIR/$only/compose.yaml" ] || die "standby@run : pas d'instance $only sur ce serveur ($SUITECRM_DIR/$only)"
  [ "$(instance_environment "$SUITECRM_DIR/$only")" = prod ] || die "standby@run : $only n'est pas une prod, elle n'est pas copiée"
  STANDBY_FORCE=1
fi

umask 002
mkdir -p "$BACKUP_DUMP_DIR"
[ -w "$BACKUP_DUMP_DIR" ] \
  || die "standby@run : $BACKUP_DUMP_DIR non modifiable par $(id -un) → make backup@init"

# Two runs would write the same dumps, and a pruning locks the repository:
# the copies of the other run would fail. Held until this run ends. Without
# flock (Git Bash), nothing is checked.
mkdir -p "$STANDBY_STATE_DIR"
if command -v flock >/dev/null; then
  exec 9>> "$STANDBY_STATE_DIR/lock"
  if ! flock -n 9; then
    if [ "${STANDBY_FORCE:-}" != 1 ] && [ "${STANDBY_MAINTENANCE:-}" != 1 ]; then
      info "Un autre passage est en cours : rien à faire, le suivant reprendra."
      exit 0
    fi
    info "Un autre passage est en cours : attente de sa fin…"
    flock 9
  fi
fi

# At the end, whatever it is: the copy that was interrupted, if any, and the
# signal to Healthchecks.io with the end of the log.
started="$(date +%s)" log="" copying=""
# shellcheck disable=SC2329 # called by the trap
on_exit () {
  local status=$1
  [ -z "$copying" ] || leave_mark standby "$copying" "$(date +%s) 1"
  [ -n "$log" ] || return 0
  if [ "$status" = 0 ]; then
    healthcheck_ping "$STANDBY_PING_FILE" "" "$(tail -n 5 "$log")"
  else
    healthcheck_ping "$STANDBY_PING_FILE" /fail "Échec (code $status) :
$(tail -n 30 "$log")"
  fi
  rm -f "$log"
}
trap 'on_exit $?' EXIT

if [ -z "$only" ] && [ -f "$STANDBY_PING_FILE" ]; then
  log="$(mktemp)"
  exec > >(tee "$log") 2>&1
  healthcheck_ping "$STANDBY_PING_FILE" /start ""
fi

printf '\n  Copies de secours (%s)\n\n' "$(date '+%F %T')"

failed=0 copied=()
# Said even when no instance follows this setting. The instances that do are
# refused one by one below; those with a standby server of their own go on.
if [ -n "$STANDBY_HOST" ] && standby_is_self "$STANDBY_HOST"; then
  info "⚠ .env : STANDBY_HOST=$STANDBY_HOST est ce serveur lui-même → make standby@check"
  [ -n "$only" ] || failed=1
fi
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  [ "$(instance_environment "$dir")" = prod ] || continue
  instance="${dir##*/}"
  [ -z "$only" ] || [ "$instance" = "$only" ] || continue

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
    [ -z "$only" ] || failed=1
    continue
  fi
  problem="$(standby_problem "$on" "$host" "$every")"
  [ -n "$problem" ] || problem="$(standby_unprepared "$host")"
  if [ -n "$problem" ]; then
    info "⚠ $instance : $problem"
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
    [ -z "$only" ] || failed=1
    continue
  fi
  if ! grep -qx "$instance-db" <<< "$running"; then
    info "⚠ $instance : base $instance-db arrêtée, copie impossible."
    leave_mark standby "$instance" "$(date +%s) 1"
    failed=1
    continue
  fi
  copying="$instance"
  dump_database "$instance-db"
  paths=("$dir" "$PWD/$BACKUP_DUMP_DIR/$instance-db.sql.gz")
  info "$instance → $host (toutes les $every min)"
  if restic_standby_unlocked "$host" backup "${paths[@]}" \
      --tag standby --tag "$instance" \
      --exclude "$BACKUP_SOURCE/**/data/db/*" \
      --exclude "$BACKUP_SOURCE/**/data/app/cache/*" \
      --exclude "$BACKUP_SOURCE/**/data/app/public/legacy/cache/*" \
      --exclude-caches; then
    printf '%s\n' "$started" > "$state"
    leave_mark standby "$instance" "$(date +%s) 0"
    copied+=("$instance")
  else
    info "⚠ $instance : copie vers $host en échec."
    leave_mark standby "$instance" "$(date +%s) 1"
    failed=1
  fi
  copying=""
done

# Once a day, from 4 a.m., whether anything was copied or not: the old copies
# go, on every standby server in use. Missed (server off) or failed, it is
# done by the next run. Not with INSTANCE: left to the scheduled run.
if [ -z "$only" ]; then
  day="$(date +%F)"
  due="$(date -d "$day 04:00" +%s)"
  [ "$started" -ge "$due" ] || due="$(date -d "$day 04:00 yesterday" +%s)"
  mapfile -t hosts < <(standby_hosts)
  pruned=0
  for host in "${hosts[@]}"; do
    state="$STANDBY_STATE_DIR/$host.pruned"
    if [ "${STANDBY_MAINTENANCE:-}" != 1 ] && [ -f "$state" ] && [ "$(cat "$state")" -ge "$due" ]; then
      continue
    fi
    info "Ménage des vieilles copies sur $host"
    pruned=1
    if standby_prune "$host"; then
      printf '%s\n' "$started" > "$state"
    else
      info "⚠ Ménage sur $host en échec : nouvel essai au prochain passage."
      failed=1
    fi
  done
  [ "$pruned" = 0 ] || leave_mark standby _changed
fi

if [ "${#copied[@]}" = 0 ]; then
  info "Aucune copie à faire maintenant."
else
  info "Copiées : ${copied[*]} (en $(( $(date +%s) - started )) s)."
fi
exit "$failed"
