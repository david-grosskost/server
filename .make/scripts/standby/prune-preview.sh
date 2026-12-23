#!/usr/bin/env bash
# Shows which copies the next pruning of make standby@run would keep and
# remove, on each standby server in use, without removing anything nor
# locking the repository.
#
# @usage make standby@prune-preview
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

mapfile -t hosts < <(standby_hosts)
[ "${#hosts[@]}" -gt 0 ] || die "standby@prune-preview : aucun serveur de secours utilisé par les prods de ce serveur → make standby@check"
for host in "${hosts[@]}"; do
  printf '\n  Ménage des copies sur %s : ce qu'"'"'il ferait\n\n' "$host"
  standby_prune "$host" --dry-run --no-lock --compact
done
printf '\n'
info "Rien n'a été supprimé."
