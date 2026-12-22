#!/usr/bin/env bash
# Checks the standby settings without copying anything: that of this server
# (STANDBY_HOST of .env), then those of each prod instance. Refused: an
# invalid value, a standby server that is this very server, or one that
# make standby@init has not prepared. Fails if anything is wrong.
#
# @usage make standby@check
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

failed=0
printf '\n  Réglages des copies de secours (%s)\n\n' "$STANDBY_NAME"

if [ -z "$STANDBY_HOST" ]; then
  info "Serveur : pas de STANDBY_HOST dans .env."
elif standby_is_self "$STANDBY_HOST"; then
  info "✘ Serveur : STANDBY_HOST=$STANDBY_HOST est ce serveur lui-même."
  failed=1
else
  info "✔ Serveur : STANDBY_HOST=$STANDBY_HOST"
fi

for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  [ "$(instance_environment "$dir")" = prod ] || continue
  instance="${dir##*/}"

  on="" host="" every=""
  while IFS='=' read -r key value; do
    case $key in
      STANDBY) on="$value" ;;
      STANDBY_HOST) host="$value" ;;
      STANDBY_EVERY) every="$value" ;;
    esac
  done < <(standby_settings "$dir")

  if [ "$on" = off ]; then
    info "– $instance : pas de copie (STANDBY=off)."
    continue
  fi
  problem="$(standby_problem "$on" "$host" "$every")"
  if [ -z "$problem" ]; then
    for file in ssh-key known-hosts password; do
      [ -f "$STANDBY_SECRETS_DIR/$host/$file" ] || problem="$host pas encore préparé → make standby@init HOST=$host"
    done
  fi
  if [ -n "$problem" ]; then
    info "✘ $instance : $problem"
    failed=1
  else
    info "✔ $instance → $host (toutes les $every min)"
  fi
done

printf '\n'
[ "$failed" = 0 ] || die "standby@check : réglages à corriger."
info "Tout est bon."
