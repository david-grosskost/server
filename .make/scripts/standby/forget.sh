#!/usr/bin/env bash
# Removes the copies of one instance that this server made on its standby
# servers (or HOST only): e.g. the copies left behind by a failover, once the
# instance runs again on its usual server, or those of a client who left.
# Refused while the instance runs here, as its copies are then in service.
# Lists them, asks to type the instance's name, then removes them for good.
#
# @usage make standby@forget INSTANCE=<instance> [HOST=<standby server>]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

[ -n "${INSTANCE:-}" ] || die "standby@forget : INSTANCE manquant → make standby@forget INSTANCE=<instance>"
[ ! -f "$SUITECRM_DIR/$INSTANCE/compose.yaml" ] \
  || die "standby@forget : $INSTANCE tourne sur ce serveur, ses copies servent au secours."

hosts=()
if [ -n "${HOST:-}" ]; then
  hosts=("$HOST")
else
  for dir in "$STANDBY_SECRETS_DIR"/*/; do
    [ -d "$dir" ] && hosts+=("$(basename "$dir")")
  done
fi
[ "${#hosts[@]}" -gt 0 ] || die "standby@forget : aucun serveur de secours préparé → make standby@init"

for host in "${hosts[@]}"; do
  printf '\n  Copies de %s sur %s\n\n' "$INSTANCE" "$host"
  restic_standby_run "$host" snapshots --tag "standby,$INSTANCE"
done

printf '\n'
read -r -p "  Supprimer définitivement ces copies ? Pour confirmer, tape le nom de l'instance ($INSTANCE) : " answer
[ "$answer" = "$INSTANCE" ] || die "standby@forget : annulé, rien n'a été supprimé."

for host in "${hosts[@]}"; do
  info "Suppression des copies de $INSTANCE sur $host…"
  # No keep rule: every copy carrying both tags goes (restic asks for
  # --unsafe-allow-remove-all to accept that).
  restic_standby_run "$host" forget --tag "standby,$INSTANCE" --unsafe-allow-remove-all --prune
done
rm -f "$BACKUP_MARKS_DIR/standby.$INSTANCE"
leave_mark standby _changed
info "Copies de $INSTANCE supprimées."
