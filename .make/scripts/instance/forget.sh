#!/usr/bin/env bash
# Forgets what this server keeps of a SuiteCRM instance that no longer runs
# here (a client who left, its staging): its data goes out of every backup,
# and its copies out of the standby servers. The other instances are never
# touched.
#
# 1. Refused while the instance runs here (any container of its Compose
#    project): only the backups of a stopped or deleted instance are
#    forgotten. Its directory may still be there (stopped, MOVED_TO): it is
#    left as it is, and the next nightly backup would save it again.
# 2. Backups (restic repository of this server): the snapshots hold all of
#    /srv, every instance together, so none can be removed for one of them.
#    restic rewrite saves each snapshot that holds this instance again
#    without its files (/srv/suitecrm/<instance>, its restorations set
#    aside, the dump of its database) and forgets the old one; prune then
#    frees the space. Snapshots without it are left as they are. The IDs of
#    the snapshots rewritten change.
# 3. The dump of its database left in data/dumps, and its copy state.
# 4. Copies on the standby servers (make standby@init): those tagged
#    standby + <instance> are removed, then pruned, as standby@forget does.
# Each part can run again: what is already forgotten is skipped.
#
# Run by a person (make instance@forget, asks to type the name when run from
# a terminal), or by the deploy user of the GitHub workflows (retire.yml of
# the devkit), through the sudo rule of make sudo@install:
#   sudo -n -u <user of /srv/server> /srv/server/.make/scripts/instance/forget.sh <instance>
# With sudo the environment is reset: the instance comes as the only argument,
# checked here (a name, never a path nor a pattern).
#
# @usage make instance@forget INSTANCE=cyclo-simon
set -euo pipefail
# Through sudo, from anywhere: the project's directory, for its relative paths.
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"
. "$ROOT/.make/scripts/lib.sh"

[ "$#" -le 1 ] || die "instance@forget : une seule instance (reçu $# arguments)"
INSTANCE="${1:-${INSTANCE:-}}"
[[ $INSTANCE =~ ^[a-z0-9][a-z0-9-]*$ ]] && [ "${#INSTANCE}" -le 63 ] \
  || die "instance@forget : INSTANCE=<instance> : minuscules, chiffres et tirets (ex. INSTANCE=cyclo-simon), reçu « $INSTANCE »"

running="$(docker ps -q --filter "label=com.docker.compose.project=$INSTANCE")"
[ "$(docker inspect -f '{{.State.Running}}' "$INSTANCE-app" 2>/dev/null)" != true ] && [ -z "$running" ] \
  || die "instance@forget : $INSTANCE tourne sur ce serveur : refusé, on n'oublie que les sauvegardes d'une instance arrêtée ou supprimée."

dir="$SUITECRM_DIR/$INSTANCE"
dump="$ROOT/$BACKUP_DUMP_DIR/$INSTANCE-db.sql.gz"
server="$(hostname -s)"

if [ -t 0 ]; then
  printf '\n  Oublier %s sur %s : ses sauvegardes, son dump et ses copies de secours, pour toujours.\n' "$INSTANCE" "$server"
  read -r -p "  Pour confirmer, tape le nom de l'instance ($INSTANCE) : " answer
  [ "$answer" = "$INSTANCE" ] || die "instance@forget : annulé, rien n'a été oublié."
fi

printf '\n  Oubli de %s sur %s (%s)\n\n' "$INSTANCE" "$server" "$(date '+%F %T')"
[ ! -e "$dir" ] || info "⚠️  $dir existe encore (arrêtée) : la prochaine sauvegarde la reprendrait. La supprimer d'abord (server.sh retire, ou close)."

done_lines=() failed=0

# 2. The backups of this server.
if [ -f "$BACKUP_PASSWORD_FILE" ]; then
  log="$(mktemp)"
  # Exact paths: /srv/suitecrm/acme never matches acme-staging (a name has
  # no dot, so neither does acme.before-restore-*).
  if restic_run rewrite --forget --retry-lock 30m \
      --exclude "$dir" \
      --exclude "$dir.before-restore-*" \
      --exclude "$dump" 2>&1 | tee "$log"; then
    rewritten="$(grep -c '^saved new snapshot' "$log" || true)"
    if [ "$rewritten" -gt 0 ]; then
      if restic_run prune --retry-lock 30m; then
        done_lines+=("sauvegardes : $rewritten instantané(s) réenregistré(s) sans $INSTANCE, place récupérée")
      else
        done_lines+=("sauvegardes : $rewritten instantané(s) réenregistré(s) sans $INSTANCE, ⚠️ place non récupérée (prune en échec : la sauvegarde de la nuit le refera)")
        failed=1
      fi
    else
      done_lines+=("sauvegardes : aucune ne contenait $INSTANCE (déjà oubliée, ou jamais sauvegardée)")
    fi
  else
    done_lines+=("sauvegardes : ❌ échec de restic rewrite, rien n'a été oublié (voir plus haut)")
    failed=1
  fi
  rm -f "$log"
else
  done_lines+=("sauvegardes : pas de dépôt restic sur ce serveur")
fi

# 3. What is left on this server's disk, out of the instance's directory.
if [ -e "$dump" ]; then
  rm -f "$dump"
  done_lines+=("dump de la base ($BACKUP_DUMP_DIR/$INSTANCE-db.sql.gz) : supprimé")
fi
rm -f "$STANDBY_STATE_DIR/$INSTANCE.last" "$BACKUP_MARKS_DIR/standby.$INSTANCE"

# 4. The copies on the standby servers.
hosts=()
for host_dir in "$STANDBY_SECRETS_DIR"/*/; do
  [ -d "$host_dir" ] && hosts+=("$(basename "$host_dir")")
done
for host in "${hosts[@]}"; do
  if ! json="$(restic_standby_run "$host" snapshots --retry-lock 30m --json --tag "standby,$INSTANCE" 2>/dev/null | tail -n 1)"; then
    done_lines+=("copies de secours sur $host : ❌ serveur injoignable, à refaire : make standby@forget INSTANCE=$INSTANCE HOST=$host")
    failed=1
    continue
  fi
  copies="$({ grep -o '"short_id"' <<< "$json" || true; } | wc -l)"
  if [ "$copies" = 0 ]; then
    done_lines+=("copies de secours sur $host : aucune")
  elif restic_standby_run "$host" forget --retry-lock 30m --tag "standby,$INSTANCE" --unsafe-allow-remove-all --prune; then
    done_lines+=("copies de secours sur $host : $copies supprimée(s)")
  else
    done_lines+=("copies de secours sur $host : ❌ échec, à refaire : make standby@forget INSTANCE=$INSTANCE HOST=$host")
    failed=1
  fi
done

# The lists of the Suite Manager: read again by the monitoring.
leave_mark backup _changed
leave_mark standby _changed

printf '\n  Oublié de %s sur %s :\n' "$INSTANCE" "$server"
for line in "${done_lines[@]}"; do
  printf '  - %s\n' "$line"
done
printf '\n'
exit "$failed"
