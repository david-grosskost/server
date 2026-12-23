#!/usr/bin/env bash
# Tries the pruning of the standby copies (make standby@run) on this machine,
# a PC or the CI, away from everything else: made-up prods, copies of the
# last days in real restic repositories, on two made-up standby servers
# reached by SFTP (standby-smoke-*). Only the clock, docker ps and docker
# exec are made up. Then removes what it created, by name, and nothing else.
# About a minute.
#
# @usage make standby@smoke
set -euo pipefail
cd "$(dirname "$0")/../../.."

# Its own settings: those of this server's .env never apply.
P=standby-smoke
WORK=.smoke-standby
export BACKUP_SOURCE="$PWD/$WORK/srv" SUITECRM_DIR="$PWD/$WORK/srv/suitecrm" BACKUP_DIR="$PWD/$WORK/srv/backups"
export BACKUP_DUMP_DIR=$WORK/srv/dumps BACKUP_CACHE_DIR=$WORK/cache BACKUP_MARKS_DIR=$WORK/marks
export STANDBY_SECRETS_DIR=$WORK/secrets STANDBY_STATE_DIR=$WORK/state STANDBY_PING_FILE=$WORK/none
export STANDBY=on STANDBY_HOST="" STANDBY_EVERY=60 STANDBY_NAME=smoke STANDBY_RECEIVE_DIR=/copies
export STANDBY_KEEP_LAST=4 STANDBY_KEEP_HOURLY=24 STANDBY_KEEP_DAILY=7
export MONITORING_ROLE=agent STANDBY_FORCE="" STANDBY_MAINTENANCE="" INSTANCE=""
. "$(dirname "$0")/../lib.sh"

# Git Bash: the paths of the containers are left as they are.
export MSYS_NO_PATHCONV=1
docker_bin="$(command -v docker)" date_bin="$(command -v date)"
linux=0
[ "$(uname -s)" != Linux ] || linux=1

# Removes the containers and files of the trial, by their names.
clean () {
  "$docker_bin" rm -f $P-a $P-b $P-lock >/dev/null 2>&1 || true
  "$docker_bin" volume rm $P-a $P-b >/dev/null 2>&1 || true
  # On Linux, what restic wrote belongs to root.
  if [ "$linux" = 1 ] && [ -d "$WORK/cache" ]; then
    "$docker_bin" run --rm -v "$PWD/$WORK:/work" "$FIREWALL_TEST_IMAGE" rm -rf /work/cache || true
  fi
  rm -rf "$WORK"
}
clean
trap clean EXIT

# ------------------------------------------------------------------ the decor

mkdir -p "$WORK/bin" "$STANDBY_STATE_DIR" "$BACKUP_DUMP_DIR" "$BACKUP_CACHE_DIR" "$STANDBY_SECRETS_DIR"
# acme and beta run (beta on the second standby server), stopped does not,
# off has STANDBY=off, lost names a server nobody prepared. gone has copies,
# but no directory any more.
for name in acme beta stopped off lost; do
  mkdir -p "$SUITECRM_DIR/$name"
  touch "$SUITECRM_DIR/$name/compose.yaml" "$SUITECRM_DIR/$name/compose.prod.yaml"
done
printf 'STANDBY=off\n' > "$SUITECRM_DIR/off/.env"
printf 'STANDBY_HOST=nobody.smoke.test\n' > "$SUITECRM_DIR/lost/.env"

cat > "$WORK/bin/docker" <<SHIM
#!/usr/bin/env bash
case \$1 in
  ps) printf '%s\n' acme-app acme-db beta-app beta-db lost-app lost-db ;;
  exec) printf 'CREATE TABLE a (b int);\n' ;;
  *) exec "$docker_bin" "\$@" ;;
esac
SHIM
cat > "$WORK/bin/date" <<SHIM
#!/usr/bin/env bash
[ -z "\${SMOKE_NOW:-}" ] || [ "\$1" = -d ] || exec "$date_bin" -d "@\$SMOKE_NOW" "\$@"
exec "$date_bin" "\$@"
SHIM
# Git Bash's has no -s.
hostname -s >/dev/null 2>&1 || printf '#!/bin/sh\necho smoke\n' > "$WORK/bin/hostname"
chmod +x "$WORK/bin/"*
export PATH="$PWD/$WORK/bin:$PATH"

# A standby server: SFTP only matters here. On Windows, the rights of a key
# in a shared folder are too open for ssh: an account without a password.
# The repositories are kept in memory: hundreds of small files.
for id in a b; do
  "$docker_bin" volume create --opt type=tmpfs --opt device=tmpfs "$P-$id" >/dev/null
  "$docker_bin" run -d --name "$P-$id" -v "$P-$id:/copies" alpine:3.22 sh -c "
    apk add -q openssh && ssh-keygen -q -A && ssh-keygen -q -t ed25519 -N '' -f /key \
      && adduser -D standby-smoke && passwd -d standby-smoke && mkdir -p /copies/smoke/restic /home/standby-smoke/.ssh \
      && cp /key.pub /home/standby-smoke/.ssh/authorized_keys && chown -R standby-smoke /copies /home/standby-smoke \
      && touch /ready && exec sleep 3600" >/dev/null
done
# Opens or closes the SFTP door of a standby server.
open_door () {
  "$docker_bin" exec "$P-$1" /usr/sbin/sshd -o Subsystem='sftp internal-sftp' \
    -o PermitEmptyPasswords="$([ "$linux" = 1 ] && printf no || printf yes)"
}
close_door () { "$docker_bin" exec "$P-$1" pkill sshd; }
address () { "$docker_bin" inspect -f '{{.NetworkSettings.Networks.bridge.IPAddress}}' "$1"; }
host_a="$(address $P-a)" host_b="$(address $P-b)"
STANDBY_HOST="$host_a"
printf 'STANDBY_HOST=%s\n' "$host_b" > "$SUITECRM_DIR/beta/.env"

today="$(date +%F)"
at () { date -d "$(date -d "$today ${2:-0} days" +%F) $1" +%s; }

# Copies of the past, made beside the repository rather than over SFTP: one
# per hour until 03:00 today for 30 hours, one per day before, for 8 days; a
# single one, 60 days old, for off.
for name in acme stopped gone; do
  for i in $(seq 0 29); do printf '%s %s\n' "$name" "$(( $(at 03:00) - i * 3600 ))"; done
  for i in $(seq 3 10); do printf '%s %s\n' "$name" "$(at 12:00 "-$i")"; done
done | while read -r name time; do
  printf '%s %s\n' "$name" "$(date -u -d "@$time" '+%F %T')"
done > "$WORK/past"
printf 'off %s\n' "$(date -u -d "@$(at 12:00 -60)" '+%F %T')" >> "$WORK/past"
grep '^acme' "$WORK/past" | sed 's/^acme/beta/' > "$WORK/past-b"

prepare () {
  local id="$1" host="$2" past="$3" secrets="$STANDBY_SECRETS_DIR/$2"
  for _ in $(seq 60); do
    "$docker_bin" exec "$P-$id" test -f /ready 2>/dev/null && break
    sleep 1
  done
  ( umask 077
    mkdir -p "$secrets"
    printf 'smoke\n' > "$secrets/password"
    "$docker_bin" exec "$P-$id" cat /key > "$secrets/ssh-key"
    "$docker_bin" exec "$P-$id" cat /etc/ssh/ssh_host_ed25519_key.pub | sed "s/^/$host /" > "$secrets/known-hosts" )
  # shellcheck disable=SC2016 # expanded in the container
  "$docker_bin" run --rm -i --volumes-from "$P-$id" --hostname "$(hostname)" --entrypoint sh \
    -e RESTIC_REPOSITORY=/copies/smoke/restic -e RESTIC_PASSWORD=smoke -e TZ=UTC "$RESTIC_IMAGE" -c '
    restic init -q
    cat > /past
    pids=
    for only in $(cut -d" " -f1 /past | sort -u); do
      grep "^$only " /past | while read -r name day time; do
        echo "$name $day $time" | restic backup -q --no-cache --stdin --tag standby --tag "$name" --time "$day $time" || exit 1
      done & pids="$pids $!"
    done
    for pid in $pids; do wait "$pid" || exit 1; done' < "$past"
  "$docker_bin" exec "$P-$id" chown -R standby-smoke /copies
  open_door "$id"
}
prepare a "$host_a" "$WORK/past" & prepare_a=$!
prepare b "$host_b" "$WORK/past-b" & prepare_b=$!
failed=0
wait "$prepare_a" || failed=1
wait "$prepare_b" || failed=1
[ "$failed" = 0 ] || die "standby@smoke : ✘ dépôts d'essai"

# ------------------------------------------------------------------ the trial

# Says what passes, or stops with the log of the last command.
#
# @param string $1 What is checked
# @param string $@ Command, true when it passes
check () {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then info "✔ $what"; return 0; fi
  tail -n 200 "$WORK/log" >&2 || true
  die "standby@smoke : ✘ $what"
}
not () { ! "$@"; }
# A run of the copies at a given time: <time> [<day, from today>].
pass () { SMOKE_NOW="$(at "$1" "${2:-0}")" "$SCRIPTS/standby/run.sh" > "$WORK/log" 2>&1; }
said () { grep -q "$1" "$WORK/log"; }
pruned () { said "Ménage des vieilles copies sur $1"; }
# The copies of a standby server, read there: one "<instance>" per line.
copies () {
  "$docker_bin" run --rm --volumes-from "$P-$1" -e RESTIC_REPOSITORY=/copies/smoke/restic -e RESTIC_PASSWORD=smoke \
    "$RESTIC_IMAGE" snapshots --no-lock --no-cache --json | grep -oE '"tags":\[[^]]*\]' | sed -E 's/.*,"([^"]+)"\]/\1/' > "$WORK/copies"
}
count () { grep -cx "$1" "$WORK/copies" || true; }
locks () { "$docker_bin" exec $P-a ls /copies/smoke/restic/locks | wc -l; }

# Both servers were pruned yesterday, at 4 a.m.
for host in "$host_a" "$host_b"; do at 04:00 -1 > "$STANDBY_STATE_DIR/$host.pruned"; done

check "3 h 45 : la prod mal réglée est signalée" not pass 03:45
check "… avec la raison" said "lost : nobody.smoke.test pas encore préparé"
check "… sans arrêter les copies des autres" said "Copiées : acme beta"
check "… et sans ménage avant 4 h" not said "Ménage"
rm -r "${SUITECRM_DIR:?}/lost"
copies a
check "39 copies avant le ménage" test "$(count acme)" = 39

SMOKE_NOW="$(at 04:00)" "$SCRIPTS/standby/prune-preview.sh" > "$WORK/log" 2>&1
check "aperçu : dit ce qui partirait" said "^remove [0-9]* snapshots"
copies a
check "… sans rien effacer" test "$(count acme)" = 39

close_door b
rm -f "$BACKUP_MARKS_DIR/standby._changed"
check "4 h, un serveur de secours injoignable : passage en échec" not pass 04:00
check "… sans aucune copie à ce passage" said "Aucune copie à faire"
check "… ménage fait sur l'autre" test "$(cat "$STANDBY_STATE_DIR/$host_a.pruned")" = "$(at 04:00)"
check "… et retenté plus tard sur celui-là" test "$(cat "$STANDBY_STATE_DIR/$host_b.pruned")" = "$(at 04:00 -1)"
check "… une seule tentative" test "$(grep -c "Ménage des vieilles copies sur $host_b" "$WORK/log")" = 1
check "… mesures à relire" test -f "$BACKUP_MARKS_DIR/standby._changed"
copies a
info "  copies gardées : acme $(count acme), arrêtée $(count stopped), retirée $(count gone), STANDBY=off $(count off)"
for name in acme stopped gone; do
  check "$name : une trentaine de copies gardées" test "$(count $name)" -ge 26 -a "$(count $name)" -le 32
done
check "STANDBY=off : sa seule copie, vieille de 60 jours, est gardée" test "$(count off)" = 1

open_door b
check "4 h 15, serveur revenu : passage réussi" pass 04:15
check "… ménage fait sur lui" pruned "$host_b"
check "… pas refait sur l'autre" not pruned "$host_a"
copies b
check "beta : une trentaine de copies gardées" test "$(count beta)" -ge 26 -a "$(count beta)" -le 32
check "4 h 30 : passage réussi" pass 04:30
check "… plus de ménage ce jour-là" not said "Ménage"

check "serveur éteint à 4 h : passage de 1 h réussi, deux jours après" pass 01:00 2
check "… ménage manqué rattrapé" pruned "$host_a"
check "… une seule fois" pass 01:15 2
check "… (pas au passage suivant)" not said "Ménage"

export INSTANCE=acme
check "INSTANCE= : copie réussie" pass 05:00 3
check "… sans ménage" not said "Ménage"
export INSTANCE="" STANDBY_MAINTENANCE=1
check "STANDBY_MAINTENANCE=1 : passage réussi" pass 01:30 2
check "… ménage forcé" pruned "$host_a"
export STANDBY_MAINTENANCE=""
check "aucun verrou laissé" test "$(locks)" = 0

# A restic killed in full work leaves its lock. Its process number is a high
# one, that none of the next container has: restic then knows at once that
# nobody holds the lock (30 minutes, otherwise).
# shellcheck disable=SC2016 # expanded in the container
"$docker_bin" run -d --name $P-lock --volumes-from $P-a --hostname "$(hostname)" --entrypoint sh \
  -e RESTIC_REPOSITORY=/copies/smoke/restic -e RESTIC_PASSWORD=smoke "$RESTIC_IMAGE" -c '
    for i in $(seq 500); do (:); done
    tail -f /dev/null | restic backup --no-cache --stdin' >/dev/null
for _ in $(seq 20); do [ "$(locks)" = 0 ] || break; sleep 1; done
"$docker_bin" kill $P-lock >/dev/null
"$docker_bin" exec $P-a chown -R standby-smoke /copies
check "restic tué en plein travail : son verrou reste" test "$(locks)" = 1
check "… il n'empêche pas le ménage suivant" pass 04:00 4
check "… et il est retiré" test "$(locks)" = 0

if command -v flock >/dev/null; then
  exec 8>> "$STANDBY_STATE_DIR/lock"
  flock 8
  check "un passage en cours : le suivant ne fait rien, sans erreur" pass 04:00 5
  check "… et le dit" said "Un autre passage est en cours"
  check "… sans copie ni ménage" not said "restic"
  ( sleep 3 ) 8>&- &
  waited=$!
  ( export INSTANCE=acme; pass 04:00 5 8>&- ) 8>&- & asked=$!
  wait "$waited"
  check "… demandé à la main, il attend" said "attente de sa fin"
  flock -u 8
  check "… puis copie" wait "$asked"
fi
info "Ménage des copies de secours : tout passe."
