#!/usr/bin/env bash
# Backs up the server: dumps every running MariaDB database, then saves
# BACKUP_SOURCE (/srv) into the restic repository, removes the snapshots out
# of the retention, and checks the repository.
#
# The raw database files (data/db) are not saved: copied while MariaDB runs,
# they may be unusable. The dumps (data/dumps of this project) replace them.
# Caches that SuiteCRM rebuilds are not saved either, nor the measures and
# logs of the monitoring (data/monitoring). Only the content of
# these directories is left out: restored, they exist, empty, with their owner.
#
# Only the SuiteCRM instances of BACKUP_ENVIRONMENTS (prod by default, set per
# server in .env) are saved: the others are left out, their database is not
# dumped. An instance's environment is the compose.<env>.yaml overlay its
# deployment copied next to compose.yaml (readable by every user, unlike
# .env.local); with none or several, it is unknown and the instance is saved.
#
# Run each night by the systemd timer (make backup@schedule), tagged nightly.
# Run by each deployment too (suitecrm-devkit deploy.yml), just before the
# version changes: tagged pre-deploy, without the retention and the check,
# left to the nightly run (quicker, and never blocked by its lock).
# Retention applies to each tag on its own: pre-deploy snapshots never push
# nightly ones out, nor the reverse.
#
# The nightly run signals Healthchecks.io (make backup@alert): start, then
# success or failure with the end of its log. No signal for 25 hours, or a
# failure, sends the alert. The pre-deploy runs send nothing: their success
# must not hide a missed night.
#
# On a server with the monitoring, each run leaves its date and result for the
# Suite Manager (leave_mark, data/backup-marks): never a reason to fail.
#
# @usage make backup@run [BACKUP_TAG=pre-deploy] [BACKUP_MAINTENANCE=0]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

# Tells whether an environment is one of BACKUP_ENVIRONMENTS.
#
# @param string $1 Environment
backed_up_environment () {
  local env
  [ "$BACKUP_ENVIRONMENTS" = all ] && return 0
  for env in $BACKUP_ENVIRONMENTS; do
    [ "$env" = "$1" ] && return 0
  done
  return 1
}

BACKUP_TAG="${BACKUP_TAG:-nightly}"
BACKUP_MAINTENANCE="${BACKUP_MAINTENANCE:-1}"
[[ $BACKUP_TAG =~ ^[a-z0-9-]+$ ]] || die "backup@run : BACKUP_TAG invalide : $BACKUP_TAG"
[[ $BACKUP_ENVIRONMENTS =~ ^[a-z0-9-]+( [a-z0-9-]+)*$ ]] \
  || die "backup@run : BACKUP_ENVIRONMENTS invalide : « $BACKUP_ENVIRONMENTS » (ex. prod, « prod demo » ou all)"

# At the end, whatever it is: the mark for the monitoring, and, for the nightly
# run, the signal to Healthchecks.io with the end of the log.
started="$(date +%s)" log=""
# shellcheck disable=SC2329 # called by the trap
on_exit () {
  local status=$1
  leave_mark backup "$BACKUP_TAG" "$started $status"
  [ -n "$log" ] || return 0
  if [ "$status" = 0 ]; then
    healthcheck_ping "$BACKUP_PING_FILE" "" "$(tail -n 5 "$log")"
  else
    healthcheck_ping "$BACKUP_PING_FILE" /fail "Échec (code $status) :
$(tail -n 30 "$log")"
  fi
  rm -f "$log"
}
trap 'on_exit $?' EXIT

# Files stay writable by the docker group: the next backup may run as
# another user (nightly: the server user, before a deployment: deploy).
umask 002
mkdir -p "$BACKUP_DUMP_DIR"
[ -w "$BACKUP_DUMP_DIR" ] \
  || die "backup@run : $BACKUP_DUMP_DIR non modifiable par $(id -un) → make backup@init (partage data/ avec le groupe docker)"

# Nightly run: signals to Healthchecks.io, and the log for the failure alert.
if [ "$BACKUP_TAG" = nightly ] && [ -f "$BACKUP_PING_FILE" ]; then
  log="$(mktemp)"
  exec > >(tee "$log") 2>&1
  healthcheck_ping "$BACKUP_PING_FILE" /start ""
fi

printf '\n  Sauvegarde de %s (%s)\n\n' "$BACKUP_SOURCE" "$(date '+%F %T')"

# SuiteCRM instances: saved, or left out with their dump.
kept=() skipped=() skipped_dirs=" " excludes=()
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  instance="${dir##*/}"
  env="$(instance_environment "$dir")"
  if [ -z "$env" ]; then
    kept+=("$instance (environnement inconnu)")
  elif backed_up_environment "$env"; then
    kept+=("$instance ($env)")
  else
    skipped+=("$instance ($env)")
    skipped_dirs+="$dir "
    # Its directory, and the dump its database container would have left.
    excludes+=(--exclude "$dir" --exclude "$PWD/$BACKUP_DUMP_DIR/$instance-db.sql.gz")
  fi
done
info "Environnements sauvegardés : $BACKUP_ENVIRONMENTS (BACKUP_ENVIRONMENTS)."
[ "${#kept[@]}" = 0 ] || info "Instances sauvegardées : ${kept[*]}"
[ "${#skipped[@]}" = 0 ] || info "Instances laissées de côté : ${skipped[*]}"

databases=0
while read -r name image project_dir; do
  case $image in
    mariadb|mariadb:*|*/mariadb|*/mariadb:*) ;;
    *) continue ;;
  esac
  # A database of an instance left out (Compose project in its directory):
  # not dumped, and its old dump not saved.
  if [ -n "$project_dir" ] && [[ $skipped_dirs == *" $project_dir "* ]]; then
    [[ " ${excludes[*]} " == *" $PWD/$BACKUP_DUMP_DIR/$name.sql.gz "* ]] \
      || excludes+=(--exclude "$PWD/$BACKUP_DUMP_DIR/$name.sql.gz")
    continue
  fi
  dump_database "$name"
  databases=$((databases + 1))
done < <(docker ps --format '{{.Names}} {{.Image}} {{.Label "com.docker.compose.project.working_dir"}}')
info "$databases base(s) exportée(s) dans $BACKUP_DUMP_DIR/."

restic_run backup "$BACKUP_SOURCE" \
  --tag "$BACKUP_TAG" \
  --exclude "$BACKUP_DIR" \
  --exclude "$PWD/$MONITORING_DATA_DIR/*/*" \
  "${excludes[@]}" \
  --exclude "$BACKUP_SOURCE/**/data/db/*" \
  --exclude "$BACKUP_SOURCE/**/data/app/cache/*" \
  --exclude "$BACKUP_SOURCE/**/data/app/public/legacy/cache/*" \
  --exclude-caches

if [ "$BACKUP_MAINTENANCE" = 0 ]; then
  info "Sauvegarde $BACKUP_TAG terminée en $(( $(date +%s) - started )) s (rétention et vérification : la nuit)."
  exit 0
fi

restic_run forget --prune --group-by host,paths,tags \
  --keep-daily "$BACKUP_KEEP_DAILY" \
  --keep-weekly "$BACKUP_KEEP_WEEKLY" \
  --keep-monthly "$BACKUP_KEEP_MONTHLY"

restic_run check

info "Sauvegarde terminée en $(( $(date +%s) - started )) s."
