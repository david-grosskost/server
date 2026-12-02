#!/usr/bin/env bash
# Copies the prod SuiteCRM instances of this server to the standby server
# (make standby@init): dumps their databases, then saves their directories
# and dumps into this server's restic repository there, tagged hourly. A
# failover restores the latest copy on the standby server.
#
# Only the prod instances: a demo is recreated, a staging is not urgent. The
# raw database files and the caches are left out, as in the nightly backup.
# Kept: STANDBY_KEEP_HOURLY hourly copies, then STANDBY_KEEP_DAILY daily ones;
# the old ones are removed by the run of 4 a.m. only (pruning over SFTP is
# slow).
#
# Run each hour by the systemd timer (make standby@schedule). Signals
# Healthchecks.io (make standby@alert): no signal for two hours, or a
# failure, sends the alert.
#
# @usage make standby@run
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
printf '\n  Copie de secours vers %s (%s)\n\n' "${STANDBY_HOST:-?}" "$(date '+%F %T')"

# The prod instances, and what they need: their directory and their dump.
paths=() instances=()
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  [ "$(instance_environment "$dir")" = prod ] || continue
  instance="${dir##*/}"
  instances+=("$instance")
  paths+=("$dir")
  if docker ps --format '{{.Names}}' | grep -qx "$instance-db"; then
    dump_database "$instance-db"
    paths+=("$PWD/$BACKUP_DUMP_DIR/$instance-db.sql.gz")
  else
    info "⚠ $instance-db arrêté : copie sans dump de la base (instance arrêtée ?)"
  fi
done
if [ "${#instances[@]}" = 0 ]; then
  info "Aucune instance de prod sur ce serveur : rien à copier."
  exit 0
fi
info "Instances copiées : ${instances[*]}"

restic_standby_run backup "${paths[@]}" \
  --tag hourly \
  --exclude "$BACKUP_SOURCE/**/data/db/*" \
  --exclude "$BACKUP_SOURCE/**/data/app/cache/*" \
  --exclude "$BACKUP_SOURCE/**/data/app/public/legacy/cache/*" \
  --exclude-caches

if [ "$(date +%H)" = 04 ] || [ "${STANDBY_MAINTENANCE:-}" = 1 ]; then
  restic_standby_run forget --prune --group-by host,tags \
    --keep-hourly "$STANDBY_KEEP_HOURLY" \
    --keep-daily "$STANDBY_KEEP_DAILY"
fi

info "Copie terminée en $(( $(date +%s) - started )) s."
