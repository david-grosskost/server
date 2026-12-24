#!/usr/bin/env bash
# Removes the Docker images nobody needs any more: for each image repository
# (ghcr.io/…/suitecrm-core, mariadb…), keeps the DOCKER_KEEP most recent tags
# (2: the version in service and the previous one, for a rollback) and every
# image a container uses, running or stopped; then the untagged images and
# the build cache. Never touches containers, volumes or /srv.
#
# The images of a client (…/suitecrm-client-<client>) all go once this server
# has nothing left of that client: no directory in SUITECRM_DIR (prod or
# staging), no container, no standby copy received from another server. In
# doubt (something unreadable, an unexpected answer), the rule above applies,
# and the reason is told. The copies are read last, once, and only when they
# decide.
#
# DRY_RUN=1 lists what would be removed, and why, without removing it.
#
# @usage make docker@prune [DRY_RUN=1] [DOCKER_KEEP=2]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

[[ $DOCKER_KEEP =~ ^[1-9][0-9]*$ ]] || die "docker@prune : DOCKER_KEEP doit être un nombre ≥ 1 (reçu « $DOCKER_KEEP »)"
dry="${DRY_RUN:-0}"

printf '\n  Nettoyage des images Docker (%s)%s\n\n' "$(date '+%F %T')" "$([ "$dry" = 1 ] && echo ', simulation')"
df -h / | awk 'NR == 2 { print "  Disque avant : " $3 " utilisés, " $4 " libres" }'

containers="$(docker ps -a --format '{{.Image}}' | sort -u)" || die "docker@prune : conteneurs illisibles, rien n'a été retiré"
used="$(xargs -r docker image inspect --format '{{.Id}}' <<< "$containers" | sort -u)" \
  || die "docker@prune : images des conteneurs illisibles, rien n'a été retiré"

# ------------------------------------------------- what is left of the clients

# The directories of the instances: "<name> <image>" per line, and what could
# not be read (in doubt).
here="" here_doubt=""
read_instances () {
  local dir image
  if ! [ -d "$SUITECRM_DIR" ] || ! [ -r "$SUITECRM_DIR" ] || ! [ -x "$SUITECRM_DIR" ]; then
    here_doubt="$SUITECRM_DIR absent ou illisible"
    return 0
  fi
  for dir in "$SUITECRM_DIR"/*/; do
    [ -d "$dir" ] || continue
    dir="${dir%/}" image=""
    if ! [ -x "$dir" ] || { [ -e "$dir/.env" ] && ! [ -r "$dir/.env" ]; }; then
      here_doubt="$dir/.env illisible"
    else
      [ ! -e "$dir/.env" ] || image="$(sed -n 's/^APP_IMAGE=//p' "$dir/.env" | tail -n 1 | tr -d '\r"')"
      # Not an instance, without its Compose file.
      [ -n "$image" ] || [ ! -e "$dir/compose.yaml" ] || here_doubt="$dir : image inconnue (APP_IMAGE absent de .env)"
    fi
    here+="${dir##*/} $image"$'\n'
  done
}

# The standby copies received from other servers: "<instance> <server>" per
# line, and what could not be read (in doubt). Read once.
copies="" copies_doubt="" copies_read=0
read_copies () {
  local path from parent known=" "
  [ "$copies_read" = 0 ] || return 0
  copies_read=1
  parent="$(dirname "$STANDBY_RECEIVE_DIR")"
  for path in secrets "$parent" "$STANDBY_RECEIVE_DIR"; do
    if [ -e "$path" ] && { ! [ -r "$path" ] || ! [ -x "$path" ]; }; then
      copies_doubt="$path illisible"
      return 0
    fi
  done
  for path in secrets/standby-from-*-password; do
    [ -e "$path" ] || continue
    from="${path#secrets/standby-from-}"
    from="${from%-password}"
    known+="$from "
    read_copies_from "$from"
  done
  for path in "$STANDBY_RECEIVE_DIR"/*/; do
    [ -d "$path" ] || continue
    from="$(basename "$path")"
    [[ $known == *" $from "* ]] || copies_doubt="copies de $from sans leur mot de passe (secrets/standby-from-$from-password)"
  done
}

# Adds the copies of one server to the list.
#
# @param string $1 Sending server
read_copies_from () {
  local list status=0 snapshot tag tags
  # run() prints the command first: only the JSON line is kept.
  list="$( { use_standby_copies "$1"; restic_run --no-lock snapshots --json; } 2>&1 )" || status=$?
  if [ "$status" != 0 ]; then
    case $status in
      11) copies_doubt="copies de $1 : dépôt verrouillé" ;;
      12) copies_doubt="copies de $1 : mot de passe refusé" ;;
      *) copies_doubt="copies de $1 illisibles : $(tail -n 1 <<< "$list" | sed -E 's/.*"message":"([^"]*)".*/\1/' | cut -c1-200)" ;;
    esac
    return 0
  fi
  list="$(grep '^\[' <<< "$list" || true)"
  [ "$list" != '[]' ] || return 0
  if ! [[ $list =~ ^\[\{.*\}\]$ ]]; then
    copies_doubt="copies de $1 : réponse inattendue de restic"
    return 0
  fi
  # Each copy has two tags: standby, and its instance.
  tags="$(grep -oE '"tags":\[[^]]*\]' <<< "$list" || true)"
  if [ "$(grep -c . <<< "$tags")" != "$(grep -oE '"short_id":' <<< "$list" | wc -l)" ]; then
    copies_doubt="copies de $1 : une copie sans nom d'instance"
    return 0
  fi
  while read -r snapshot; do
    tag="$(grep -oE '"[^"]*"' <<< "${snapshot#\"tags\":}" | tr -d '"' | grep -vx standby || true)"
    if [[ $tag =~ ^[a-z0-9][a-z0-9-]*$ ]]; then
      copies+="$tag $1"$'\n'
    else
      copies_doubt="copies de $1 : une copie sans nom d'instance"
      return 0
    fi
  done < <(sort -u <<< "$tags")
}

# Decides for the images of a client: gone=1 when nothing is left of it here,
# and why in either case.
#
# @param string $1 Image repository
# @param string $2 Client
gone=0 why=""
look_for_client () {
  local name image from ids
  gone=0
  while read -r name image; do
    # A directory set aside (<name>.before-failover-…) counts too.
    case ${name%%.*} in "$2"|"staging-$2") why="dossier $name"; return 0 ;; esac
    [ "$image" != "$1" ] || { why="dossier $name"; return 0; }
  done <<< "$here"
  while read -r image; do
    [ "${image%:*}" != "$1" ] && [ "${image%%@*}" != "$1" ] || { why="conteneur"; return 0; }
  done <<< "$containers"
  # A container may name its image by its identifier.
  if ! ids="$(docker images --no-trunc "$1" --format '{{.ID}}')" || [ -z "$ids" ]; then
    why="dans le doute, images illisibles"
    return 0
  fi
  while read -r image; do
    ! grep -qxF "$image" <<< "$used" || { why="conteneur"; return 0; }
  done <<< "$ids"
  if [ -n "$here_doubt" ]; then why="dans le doute, $here_doubt"; return 0; fi
  read_copies
  while read -r name from; do
    case $name in "$2"|"staging-$2") why="copies de secours de $from"; return 0 ;; esac
  done <<< "$copies"
  if [ -n "$copies_doubt" ]; then why="dans le doute, $copies_doubt"; return 0; fi
  gone=1 why="client retiré : ni dossier, ni conteneur, ni copie de secours ici"
}

# ------------------------------------------------------------------ the images

read_instances
removed=0 failed=0

# One line per tag: repository, tag, image id, creation date (sortable).
while IFS=$'\t' read -r repository; do
  rank=0 gone=0
  if [[ $repository =~ /suitecrm-client-([a-z0-9][a-z0-9-]*)$ ]]; then
    client="${BASH_REMATCH[1]}"
    look_for_client "$repository" "$client"
    [ "$gone" = 1 ] || info "client  $client : règle habituelle ($why)"
  fi
  while IFS=$'\t' read -r _created tag id; do
    rank=$((rank + 1))
    reason="plus ancienne que les $DOCKER_KEEP dernières"
    if [ "$gone" = 1 ]; then
      reason="$why"
    elif [ "$rank" -le "$DOCKER_KEEP" ]; then
      info "garde   $repository:$tag"
      continue
    elif grep -qx "$id" <<< "$used"; then
      info "garde   $repository:$tag (utilisée par un conteneur)"
      continue
    fi
    if [ "$dry" = 1 ]; then
      info "retire  $repository:$tag (simulation ; $reason)"
    elif docker rmi "$repository:$tag" >/dev/null; then
      info "retire  $repository:$tag ($reason)"
    else
      info "⚠ non retirée : $repository:$tag (refus de Docker, voir plus haut)"
      failed=$((failed + 1))
      continue
    fi
    removed=$((removed + 1))
  done < <(docker images --no-trunc "$repository" --format '{{.CreatedAt}}\t{{.Tag}}\t{{.ID}}' \
    | grep -v $'\t<none>\t' | sort -r)
done < <(docker images --format '{{.Repository}}' | grep -vx '<none>' | sort -u)

if [ "$dry" != 1 ]; then
  # Untagged images (left by updates) and the build cache (nothing is built here).
  docker image prune -f >/dev/null
  docker builder prune -f >/dev/null
fi

df -h / | awk 'NR == 2 { print "  Disque après : " $3 " utilisés, " $4 " libres" }'
info "$removed image(s) $([ "$dry" = 1 ] && echo 'à retirer' || echo 'retirée(s)')$([ "$failed" = 0 ] || printf ', %s refusée(s)' "$failed"), plus les images sans nom et le cache de build."
