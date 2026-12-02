#!/usr/bin/env bash
# On a standby server: pulls in advance the image of each prod whose copies
# it receives (the version of its latest copy), so that a failover does not
# wait for it. Does nothing on a server that receives no copies.
#
# Run each night by the systemd timer of make standby@schedule.
#
# @usage make standby@prepare
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

found=0
for password in secrets/standby-from-*-password; do
  [ -f "$password" ] || continue
  found=1
  from="${password#secrets/standby-from-}"
  from="${from%-password}"
  use_standby_copies "$from"
  # The latest copy of each instance: its tags are standby and its name.
  # run() prints the command first: only the JSON line is kept.
  latest="$(restic_run --no-lock snapshots --tag standby --json | grep '^\[' | python3 -c '
import json, sys
latest = {}
for snap in json.load(sys.stdin):
    for tag in snap.get("tags") or []:
        if tag != "standby" and (tag not in latest or snap["time"] > latest[tag][0]):
            latest[tag] = (snap["time"], snap["id"])
for tag, (_, sid) in sorted(latest.items()):
    print(tag, sid)
')"
  while read -r instance id; do
    [[ $instance =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
    image="$(restic_run --no-lock dump "$id" "$SUITECRM_DIR/$instance/.env" | sed -n 's/^APP_IMAGE=//p' | tail -n 1)"
    version="$(restic_run --no-lock dump "$id" "$SUITECRM_DIR/$instance/.env.local" | sed -n 's/^APP_VERSION=//p' | tail -n 1)"
    if ! [[ $image =~ ^[a-z0-9./_-]+$ ]] || ! [[ $version =~ ^[A-Za-z0-9._-]+$ ]]; then
      info "⚠ $instance ($from) : image ou version illisible dans sa copie"
      continue
    fi
    info "$instance ($from) : $image:$version"
    run docker pull -q "$image:$version"
  done <<< "$latest"
done
[ "$found" = 1 ] || info "Ce serveur ne reçoit aucune copie : rien à préparer."
