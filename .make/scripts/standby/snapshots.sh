#!/usr/bin/env bash
# Lists the copies of this server on each standby server it copies to
# (or HOST only), then their size.
#
# @usage make standby@snapshots [HOST=<standby server>]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

hosts=()
if [ -n "${HOST:-}" ]; then
  hosts=("$HOST")
else
  for dir in "$STANDBY_SECRETS_DIR"/*/; do
    [ -d "$dir" ] && hosts+=("$(basename "$dir")")
  done
fi
[ "${#hosts[@]}" -gt 0 ] || die "standby@snapshots : aucun serveur de secours préparé → make standby@init"
for host in "${hosts[@]}"; do
  printf '\n  Copies sur %s\n\n' "$host"
  restic_standby_run "$host" snapshots
  restic_standby_run "$host" stats --mode raw-data
done
