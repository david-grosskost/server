#!/usr/bin/env bash
# Tries the clean-up of the images (make docker@prune) on this machine, a PC
# or the CI, without Docker: a made-up docker command, whose images,
# containers and standby copies are lines of text in a work folder, and
# made-up instances. The real Docker is out of reach: the made-up command comes
# first, never calls it, and DOCKER_HOST leads nowhere. Can only remove the
# work folder, .smoke-docker. A few seconds.
#
# @usage make docker@smoke
set -euo pipefail
cd "$(dirname "$0")/../../.."
SCRIPT="$PWD/.make/scripts/docker/prune.sh"
ROOT="$PWD/.smoke-docker"

die () { printf '%s\n' "$*" >&2; exit 1; }
info () { printf '  %s\n' "$*"; }
clean () { chmod -R u+rwX "$ROOT" 2>/dev/null || true; rm -rf "${ROOT:?}"; }
clean
trap clean EXIT

# ------------------------------------------------------------------ the decor

mkdir -p "$ROOT/bin"
# images: repository, tag, identifier, date. containers: what docker ps says.
# copies.<server>: the answer of restic; copies.<server>.status: its exit code.
cat > "$ROOT/bin/docker" <<'SHIM'
#!/usr/bin/env bash
set -euo pipefail
cd "$SMOKE_WORK"
printf '%s\n' "$*" >> calls
case "$1 ${2:-}" in
  'ps -a') cat containers ;;
  'image inspect')
    shift 4
    for name in "$@"; do
      awk -v name="$name" '$1 ":" $2 == name || $3 == name { print $3; found = 1 } END { exit !found }' images
    done ;;
  'images --no-trunc')
    case $5 in
      '{{.ID}}') awk -v name="$3" '$1 == name { print $3 }' images ;;
      *) awk -v name="$3" '$1 == name { print $4 "\t" $2 "\t" $3 }' images ;;
    esac ;;
  'images --format') awk '{ print $1 }' images ;;
  'image prune'|'builder prune') ;;
  rmi\ *)
    [ ! -e refuse ] || { echo 'refus' >&2; exit 1; }
    awk -v name="$2" '$1 ":" $2 != name' images > images.new && mv images.new images ;;
  'run --rm')
    # restic: the repository says which server.
    server="$(printf '%s\n' "$@" | sed -nE 's|.*/standby/([^/]+)/restic:/repo$|\1|p')"
    [[ " $* " == *" --no-lock snapshots --json "* ]]
    cat "copies.$server"
    exit "$(cat "copies.$server.status" 2>/dev/null || echo 0)" ;;
  *) echo "docker $* : inattendu" >&2; exit 99 ;;
esac
SHIM
printf '#!/usr/bin/env bash\nexec "$@"\n' > "$ROOT/bin/sudo"
chmod +x "$ROOT/bin/docker" "$ROOT/bin/sudo"
export PATH="$ROOT/bin:$PATH" DOCKER_HOST=tcp://127.0.0.1:1
[ "$(command -v docker)" = "$ROOT/bin/docker" ] || die "docker@smoke : le faux docker n'est pas en place, arrêt"

# Its own settings: those of this server's .env never apply.
export DOCKER_KEEP=2 DRY_RUN=0
R=ghcr.io/smoke

# The work folder of a group of cases, which run at the same time.
#
# @param string $1 Group
enter () {
  WORK="$ROOT/$1"
  mkdir -p "$WORK/server"
  export SMOKE_WORK="$WORK" BACKUP_SOURCE="$WORK/srv" SUITECRM_DIR="$WORK/srv/suitecrm" BACKUP_DIR="$WORK/srv/backups"
  export STANDBY_RECEIVE_DIR="$WORK/srv/backups/standby"
}

# Starts a case again: three images of each repository; acme has nothing left
# here, vps-far sends the copies of delta.
#
# @param string $@ More image repositories
reset () {
  local name n
  chmod -R u+rwX "$WORK/srv" 2>/dev/null || true
  rm -rf "${WORK:?}/srv" "${WORK:?}/server/secrets" "${WORK:?}"/{images,containers,calls,refuse} "${WORK:?}"/copies.*
  mkdir -p "$SUITECRM_DIR" "$WORK/server/secrets"
  for name in "$@" suitecrm-client-acme suitecrm-client-delta; do
    for n in 1 2 3; do printf '%s v%s sha256:%s-%s 2026-12-0%s\n' "$R/$name" "$n" "$name" "$n" "$n"; done
  done > "$WORK/images"
  : > "$WORK/calls"
  : > "$WORK/containers"
  server vps-far "$(copy delta 1),$(copy delta 2)"
}
# A made-up instance: <directory> <image>.
instance () {
  mkdir -p "$SUITECRM_DIR/$1"
  touch "$SUITECRM_DIR/$1/compose.yaml"
  printf 'APP_SLUG=%s\nAPP_IMAGE=%s\n' "$1" "$2" > "$SUITECRM_DIR/$1/.env"
}
# One copy, as restic 0.19 tells it: <instance> <number>.
copy () { printf '{"time":"2026-12-24T09:00:0%sZ","paths":["/srv"],"tags":["standby","%s"],"id":"%s","short_id":"%s"}' "$2" "$1" "$2" "$2"; }
# A server that sends its copies here: <name> <copies>.
server () {
  mkdir -p "$STANDBY_RECEIVE_DIR/$1/restic"
  touch "$STANDBY_RECEIVE_DIR/$1/restic/config"
  printf 'smoke\n' > "$WORK/server/secrets/standby-from-$1-password"
  printf '[%s]\n' "$2" > "$WORK/copies.$1"
}
prune () { ( cd "$WORK/server" && "$SCRIPT" ) > "$WORK/log" 2>&1; }

# ------------------------------------------------------------------ the trial

# Says what passes, or stops with the log of the last command.
#
# @param string $1 What is checked
# @param string $@ Command, true when it passes
check () {
  local what="$1"
  shift
  if "$@" >/dev/null 2>&1; then info "✔ $what"; return 0; fi
  cat "$WORK/log" >&2 || true
  die "docker@smoke : ✘ $what"
}
not () { ! "$@"; }
said () { grep -qF -- "$1" "$WORK/log"; }
# The tags left of an image: <name> <tags>.
left () { [ "$(awk -v name="$R/$1" '$1 == name { printf "%s ", $2 }' "$WORK/images")" = "$2" ]; }
read_copies () { grep -q '^run ' "$WORK/calls"; }
# A case where acme keeps its two latest images: <case> <reason told>.
kept () {
  check "$1 : passage réussi" prune
  check "… ses deux dernières images restent" left suitecrm-client-acme "v2 v3 "
  check "… et la raison est dite" said "client  acme : règle habituelle ($2"
}

group_usual () {
  reset suitecrm-core suitecrm-client-beta
  printf 'mariadb 11.8 sha256:db 2026-11-01\n' >> "$WORK/images"
  printf '%s\n' "$R/suitecrm-client-beta:v3" mariadb:11.8 "$R/suitecrm-core:v1" > "$WORK/containers"
  instance beta "$R/suitecrm-client-beta"
  cp "$WORK/images" "$WORK/before"
  DRY_RUN=1 check "simulation : passage réussi" prune
  check "… rien n'est effacé" cmp "$WORK/images" "$WORK/before"
  check "… aucun ordre d'effacement" not grep -qE '^(rmi|image prune|builder prune)' "$WORK/calls"
  check "… client retiré : raison dite" said "retire  $R/suitecrm-client-acme:v3 (simulation ; client retiré : ni dossier, ni conteneur, ni copie de secours ici)"
  check "… vieille image : raison dite" said "retire  $R/suitecrm-client-beta:v1 (simulation ; plus ancienne que les 2 dernières)"

  : > "$WORK/calls"
  check "ménage : passage réussi" prune
  check "… client retiré : plus aucune image" left suitecrm-client-acme ""
  check "… client en service : deux images" left suitecrm-client-beta "v2 v3 "
  check "… copies de secours reçues : deux images" left suitecrm-client-delta "v2 v3 "
  check "… avec la raison" said "client  delta : règle habituelle (copies de secours de vps-far)"
  check "… core : deux images, et celle d'un conteneur" left suitecrm-core "v1 v2 v3 "
  check "… MariaDB gardée" grep -q '^mariadb 11.8' "$WORK/images"
  check "… copies lues une seule fois" test "$(grep -c '^run ' "$WORK/calls")" = 1
}

group_directories () {
  reset; instance acme "$R/suitecrm-client-acme"; instance delta "$R/suitecrm-client-delta"
  kept "prod arrêtée, sans conteneur" "dossier acme"
  check "… copies jamais lues, aucune n'est en jeu" not read_copies
  reset; instance staging-acme "$R/suitecrm-client-acme"
  kept "staging seul" "dossier staging-acme"
  reset; instance autre-nom "$R/suitecrm-client-acme"
  kept "dossier d'un autre nom, même image" "dossier autre-nom"
  reset; instance acme-2 "$R/suitecrm-client-acme-2"
  check "client au nom voisin : passage réussi" prune
  check "… il ne retient pas les images d'acme" left suitecrm-client-acme ""
}

group_containers () {
  reset; printf '%s\n' "$R/suitecrm-client-acme:v3" >> "$WORK/containers"
  kept "conteneur seul" "conteneur"
  reset; printf 'sha256:suitecrm-client-acme-2\n' >> "$WORK/containers"
  kept "conteneur qui nomme l'image par son identifiant" "conteneur"
  reset; printf '%s\n' "$R/suitecrm-client-acme:v1" >> "$WORK/containers"
  check "conteneur sur la plus vieille image : passage réussi" prune
  check "… elle est gardée aussi" left suitecrm-client-acme "v1 v2 v3 "
}

group_copies () {
  reset; server vps-two "$(copy acme 1)"
  kept "copies de secours d'un deuxième serveur" "copies de secours de vps-two"
  reset; server vps-two ""
  check "serveur sans aucune copie : passage réussi" prune
  check "… client retiré : plus aucune image" left suitecrm-client-acme ""
  reset; rm -r "$WORK/server/secrets" "$STANDBY_RECEIVE_DIR"
  check "serveur qui ne reçoit pas de copies : passage réussi" prune
  check "… clients retirés : plus aucune image" left suitecrm-client-delta ""
}

group_locked () {
  reset; echo 11 > "$WORK/copies.vps-far.status"
  kept "dépôt verrouillé" "dans le doute, copies de vps-far : dépôt verrouillé)"
  reset; echo 12 > "$WORK/copies.vps-far.status"
  kept "mauvais mot de passe" "dans le doute, copies de vps-far : mot de passe refusé)"
  reset; echo 1 > "$WORK/copies.vps-far.status"; echo '{"message_type":"exit_error","code":1,"message":"Fatal: disque en panne"}' > "$WORK/copies.vps-far"
  kept "copies illisibles" "dans le doute, copies de vps-far illisibles : Fatal: disque en panne)"
  reset; rm "$STANDBY_RECEIVE_DIR/vps-far/restic/config"
  kept "dépôt absent" "dans le doute, copies de vps-far illisibles : secours : aucune copie"
  reset; rm "$WORK/server/secrets/standby-from-vps-far-password"
  kept "copies sans leur mot de passe" "dans le doute, copies de vps-far sans leur mot de passe"
}

group_answers () {
  local answer
  for answer in '' null 'bonjour' '[{"time":"2026'; do
    reset; printf '%s\n' "$answer" > "$WORK/copies.vps-far"
    kept "réponse inattendue (« $answer »)" "dans le doute, copies de vps-far : réponse inattendue"
  done
}

group_doubts () {
  reset; printf '[%s,{"id":"3","short_id":"3"}]\n' "$(copy delta 1)" > "$WORK/copies.vps-far"
  kept "copie sans étiquette" "dans le doute, copies de vps-far : une copie sans nom"
  reset; server vps-far "$(copy '' 1)"
  kept "copie sans instance" "dans le doute, copies de vps-far : une copie sans nom"
  reset; mkdir "$SUITECRM_DIR/inconnue"; touch "$SUITECRM_DIR/inconnue/compose.yaml"
  kept "instance à l'image inconnue" "dans le doute, $SUITECRM_DIR/inconnue : image inconnue"
  check "… copies pas lues pour rien" not read_copies
  reset; rm -r "$SUITECRM_DIR"
  kept "dossier des instances absent" "dans le doute, $SUITECRM_DIR absent"
  # Windows and root read everything.
  if [ "$(uname -s)" = Linux ] && [ "$(id -u)" != 0 ]; then
    reset; instance secret "$R/suitecrm-core"; chmod 000 "$SUITECRM_DIR/secret/.env"
    kept "réglages d'une instance illisibles" "dans le doute, $SUITECRM_DIR/secret/.env illisible"
    reset; chmod 000 "$STANDBY_RECEIVE_DIR"
    kept "dossier des copies illisible" "dans le doute, $STANDBY_RECEIVE_DIR illisible"
  fi
}

group_failures () {
  reset; touch "$WORK/refuse"
  check "Docker refuse un effacement : le ménage continue" prune
  check "… et le dit" said "⚠ non retirée : $R/suitecrm-client-acme:v3"
  reset; printf 'sans-image:1\n' >> "$WORK/containers"
  check "conteneurs illisibles : arrêt" not prune
  check "… sans rien effacer" left suitecrm-client-acme "v1 v2 v3 "
}

groups=(usual directories containers copies locked answers doubts failures) pids=() failed=0
for group in "${groups[@]}"; do
  ( enter "$group"; "group_$group" ) > "$ROOT/$group.log" 2>&1 &
  pids+=($!)
done
for i in "${!groups[@]}"; do
  wait "${pids[$i]}" || failed=1
  cat "$ROOT/${groups[$i]}.log"
done
[ "$failed" = 0 ] || die "docker@smoke : ✘ voir plus haut"
info "Ménage des images : tout passe."
