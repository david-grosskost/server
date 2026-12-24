#!/usr/bin/env bash
# Publishes the state of the backups with the measures of the monitoring, in
# data/monitoring/state/backups.prom: the snapshots of this server (make
# backup@run) and its copies on the standby servers (make standby@run), the
# last attempts, the interval of the copies of each prod, the size of the
# repositories. The Suite Manager shows them. See docs/surveillance.md for
# the names and the labels.
#
# Run every minute by a systemd timer of its own: slow or stuck (SFTP), it
# never holds make monitoring@collect. restic is run only when a repository
# may have changed: after a backup or a copy (they leave a mark in
# data/backup-marks, whoever runs them), and every 12 hours. A failed reading
# is tried again after 15 minutes. What was read before stays published, with
# its date: server_backup_read_timestamp_seconds.
#
# Reads only, and never locks a repository. The prods held by a snapshot are
# looked up once, then kept: a snapshot never changes (make instance@forget
# makes new ones, with other IDs).
#
# @usage make monitoring@backups [FORCE=1]
#   (FORCE: reads every repository again now)
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@backups
umask 022
cache="$MONITORING_DATA_DIR/backups"
output="$MONITORING_DATA_DIR/state/backups.prom"
mkdir -p "$cache" "$MONITORING_DATA_DIR/state"
FORCE="${FORCE:-}"
failed=0

# Whether a repository has to be read now.
#
# @param string $1 Kind of its marks: backup or standby
# @param string $2 Its directory in the cache
due () {
  [ "$FORCE" != 1 ] && [ -f "$2/tried" ] || return 0
  [ -z "$(find "$BACKUP_MARKS_DIR" -type f -name "$1.*" -newer "$2/tried" 2>/dev/null | head -n 1)" ] || return 0
  if [ -f "$2/read" ] && ! [ "$2/tried" -nt "$2/read" ]; then
    [ -z "$(find "$2/read" -mmin -720)" ]
  else
    [ -z "$(find "$2/tried" -mmin -15)" ]
  fi
}

# Runs restic on a repository, without its lock: that of this server, or
# that of a standby server.
#
# @param string $1 Standby server, empty for the backups of this server
# @param string $@ restic arguments
read_restic () {
  local host="$1"
  shift
  if [ -z "$host" ]; then restic_run --no-lock "$@"; else restic_standby_run "$host" --no-lock "$@"; fi
}

# Prints the snapshots of restic's JSON, one per line: <id> <time> <tag,tag>.
snapshot_lines () {
  local line time
  # One snapshot per line: each starts with its time.
  sed 's/{"time":/\n&/g' | while IFS= read -r line; do
    [[ $line =~ ^\{\"time\":\"([^\"]+)\" ]] || continue
    time="$(date -d "${BASH_REMATCH[1]}" +%s)" || return 1
    [[ $line =~ \"id\":\"([0-9a-f]{64})\" ]] || return 1
    printf '%s %s ' "${BASH_REMATCH[1]}" "$time"
    if [[ $line =~ \"tags\":\[([^]]*)\] ]]; then printf '%s' "${BASH_REMATCH[1]//\"/}"; fi
    printf '\n'
  done
}

# Prints the prods a snapshot of this server holds: the directories of
# /srv/suitecrm whose only overlay is compose.prod.yaml, stagings aside (as
# instance_environment and make monitoring@collect tell them).
#
# @param string $1 Snapshot
snapshot_prods () {
  local file="$cache/contents/$1" listing dir dirs=() asked missing=()
  if [ ! -f "$file" ]; then
    # Those of today and of the other snapshots, asked at once: a second
    # reading is needed only for one never seen. A name not there is ignored.
    mapfile -t dirs < <({
      for dir in "$SUITECRM_DIR"/*/; do [ ! -f "$dir/compose.yaml" ] || basename "$dir"; done
      cat "$cache/contents/"* 2>/dev/null
    } | grep -xE '[a-z0-9][a-z0-9-]*' | sort -u)
    asked=" ${dirs[*]} "
    listing="$(read_restic "" ls "$1" "$SUITECRM_DIR" "${dirs[@]/#/$SUITECRM_DIR/}")" || return 1
    while IFS= read -r dir; do
      [[ $dir == "$SUITECRM_DIR"/* ]] || continue
      dir="${dir#"$SUITECRM_DIR"/}"
      [[ $dir =~ ^[a-z0-9][a-z0-9-]*$ ]] && [[ $asked != *" $dir "* ]] || continue
      missing+=("$SUITECRM_DIR/$dir")
    done <<< "$listing"
    if [ "${#missing[@]}" != 0 ]; then
      listing+=$'\n'"$(read_restic "" ls "$1" "${missing[@]}")" || return 1
    fi
    mkdir -p "$cache/contents"
    awk -v root="$SUITECRM_DIR/" 'index($0, root) == 1 {
      if (split(substr($0, length(root) + 1), part, "/") != 2) next
      if (part[2] !~ /^compose\..+\.yaml$/) next
      overlays[part[1]]++
      if (part[2] == "compose.prod.yaml") prod[part[1]] = 1
    } END { for (name in prod) if (overlays[name] == 1 && name !~ /^staging-/ && name ~ /^[a-z0-9][a-z0-9-]*$/) print name }' \
      <<< "$listing" | sort > "$file.tmp"
    mv "$file.tmp" "$file"
  fi
  cat "$file"
}

# Reads a repository again when it is due: its snapshots, then, once a day,
# its size (slow over SFTP).
#
# @param string $1 Kind: backup or standby
# @param string $2 Standby server, empty for the backups of this server
read_repository () {
  local kind="$1" host="$2" dir json lines id time tags tag prod prods name size
  dir="$cache/$kind${host:+.$host}"
  mkdir -p "$dir"
  due "$kind" "$dir" || return 0
  # Dated before the reading: what changes meanwhile is read again, and a
  # reading that never ends is not started again at once.
  touch "$dir/tried"
  json="$(read_restic "$host" snapshots --json | grep '^\[')" || return 1
  lines="$(snapshot_lines <<< "$json")" || return 1

  while read -r id time tags; do
    [ -n "$id" ] || continue
    if [ "$kind" = backup ]; then
      tag="${tags%%,*}"
      [[ $tag =~ ^[a-z0-9-]*$ ]] || tag=""
      prods="$(snapshot_prods "$id")" || return 1
      name="server_backup_timestamp_seconds{type=\"$tag\",snapshot=\"${id:0:8}\""
      if [ -z "$prods" ]; then
        printf '%s} %s\n' "$name" "$time"
      else
        while read -r prod; do
          printf '%s,client="%s",environment="prod"} %s\n' "$name" "$prod" "$time"
        done <<< "$prods"
      fi
    else
      # Its tags: standby, and the instance.
      for prod in ${tags//,/ }; do
        [ "$prod" != standby ] && [[ $prod =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
        printf 'server_standby_timestamp_seconds{kept_on="%s",snapshot="%s",client="%s",environment="prod"} %s\n' \
          "$host" "${id:0:8}" "$prod" "$time"
      done
    fi
  done <<< "$lines" > "$dir/snapshots.tmp"
  mv "$dir/snapshots.tmp" "$dir/snapshots"
  touch -r "$dir/tried" "$dir/read"

  # What was known of snapshots gone since.
  if [ "$kind" = backup ]; then
    for id in "$cache/contents/"*; do
      [ -f "$id" ] || continue
      [[ $lines == *"${id##*/} "* ]] || rm -f "$id"
    done
  fi

  if [ "$FORCE" = 1 ] || [ -z "$(find "$dir/size" -mmin -1200 2>/dev/null)" ]; then
    size="$(read_restic "$host" stats --mode raw-data --json | sed -nE 's/.*"total_size":([0-9]+).*/\1/p')" || size=""
    [ -n "$size" ] || info "⚠ Taille du dépôt non lue${host:+ ($host)} : l'ancienne reste."
    [ -z "$size" ] || printf '%s\n' "$size" > "$dir/size"
  fi
}

# ----------------------------------------------------------- the repositories

if [ -f "$BACKUP_PASSWORD_FILE" ]; then
  read_repository backup "" \
    || { info "⚠ Sauvegardes de ce serveur illisibles (nouvel essai dans 15 minutes)."; failed=1; }
fi
hosts=()
for dir in "$STANDBY_SECRETS_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/password" ] && [[ ${dir##*/} =~ ^[a-z0-9][a-z0-9.-]*$ ]] || continue
  hosts+=("${dir##*/}")
done
for host in "${hosts[@]}"; do
  read_repository standby "$host" && continue
  if [ -f "$cache/standby.$host/read" ]; then
    info "⚠ Copies gardées sur $host illisibles (nouvel essai dans 15 minutes)."
    failed=1
  else
    # Never read: make standby@init is done here, but the other server has not
    # let this one in yet (make standby@authorize). Not a failure.
    info "Copies gardées sur $host : jamais lues. Ce serveur y est-il autorisé ? → make standby@init HOST=$host"
  fi
done

# ---------------------------------------------------------------- the measures

# Keeps the lines of a measure, printed together at the end.
declare -A measures=()
add () { measures[$1]+="$1$2"$'\n'; }

# The last attempt a mark tells: its date, and whether it succeeded.
#
# @param string $1 Mark
# @param string $2 Measure, without its end
# @param string $3 Labels
add_attempt () {
  local at="" status=""
  [ -f "$1" ] || return 0
  read -r at status _ < "$1" || true
  [[ $at =~ ^[0-9]+$ && $status =~ ^[0-9]+$ ]] || return 0
  add "$2_attempt_timestamp_seconds" "{$3} $at"
  add "$2_attempt_success" "{$3} $((status == 0))"
}

for mark in "$BACKUP_MARKS_DIR"/backup.*; do
  tag="${mark##*/backup.}"
  [[ $tag =~ ^[a-z0-9-]+$ ]] || continue
  add_attempt "$mark" server_backup "type=\"$tag\""
done

running=$'\n'"$(docker ps --format '{{.Names}}')"$'\n'
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  instance="${dir##*/}"
  [[ $instance =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
  [ "$(instance_environment "$dir")" = prod ] || continue
  labels="client=\"$instance\",environment=\"prod\""

  # The same settings, and the same refusals, as make standby@run.
  on="" host="" every=""
  while IFS='=' read -r key value; do
    case $key in
      STANDBY) on="$value" ;;
      STANDBY_HOST) host="$value" ;;
      STANDBY_EVERY) every="$value" ;;
    esac
  done < <(standby_settings "$dir")
  reason=""
  if [ "$on" = off ]; then reason=off
  elif [ -z "$host" ]; then reason=no-host
  elif [ -n "$(standby_problem "$on" "$host" "$every")" ]; then reason=invalid
  elif [ ! -f "$STANDBY_SECRETS_DIR/$host/password" ]; then reason=not-prepared
  elif [[ $running != *$'\n'"$instance-app"$'\n'* ]]; then reason=stopped
  fi
  if [ -n "$reason" ]; then
    add server_standby_disabled "{$labels,reason=\"$reason\"} 1"
  else
    add server_standby_interval_seconds "{$labels,kept_on=\"$host\"} $((every * 60))"
  fi
  add_attempt "$BACKUP_MARKS_DIR/standby.$instance" server_standby "$labels"
done

for dir in "$cache/backup" "${hosts[@]/#/$cache/standby.}"; do
  [ -d "$dir" ] || continue
  name=server_backup labels=""
  if [ "$dir" != "$cache/backup" ]; then
    name=server_standby labels="{kept_on=\"${dir#"$cache/standby."}\"}"
  fi
  [ ! -s "$dir/snapshots" ] || measures[${name}_timestamp_seconds]+="$(cat "$dir/snapshots")"$'\n'
  [ ! -f "$dir/read" ] || add "${name}_read_timestamp_seconds" "$labels $(stat -c %Y "$dir/read")"
  [ ! -s "$dir/size" ] || add "${name}_repository_bytes" "$labels $(cat "$dir/size")"
done

{
  for name in "${!measures[@]}"; do
    printf '# TYPE %s gauge\n%s' "$name" "${measures[$name]}"
  done
} > "$output.tmp"
mv "$output.tmp" "$output"

# Run by hand: what is published.
if [ -t 1 ]; then
  info "$(grep -oE '^server_backup_timestamp_seconds.*snapshot="[^"]+"' "$output" | grep -oE 'snapshot=.*' | cut -d'"' -f2 | sort -u | wc -l) sauvegarde(s), $(grep -c '^server_standby_timestamp_seconds' "$output" || true) copie(s) de secours, $(grep -vc '^#' "$output" || true) série(s) publiée(s)."
fi
exit "$failed"
