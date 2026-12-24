# Shared by the ansible scripts. Sourced, never executed.
# shellcheck shell=bash
# Variables below are used by the scripts that source this file.
# shellcheck disable=SC2034
. "$(dirname "${BASH_SOURCE[0]}")/../lib.sh"

# Ansible does not run on Windows: it runs in a container, built from
# ansible/Dockerfile. Only ansible/ is mounted in it, read-only.
ANSIBLE_IMAGE="${ANSIBLE_IMAGE:-server-ansible}"
# docker, or podman (the trial of the CI, which removes Docker).
ANSIBLE_ENGINE="${ANSIBLE_ENGINE:-docker}"
# Tests only: another inventory (relative to ansible/), and more arguments
# for the container.
ANSIBLE_INVENTORY_FILE="${ANSIBLE_INVENTORY_FILE:-inventory/hosts.yml}"
ANSIBLE_ENGINE_ARGS="${ANSIBLE_ENGINE_ARGS:-}"
# More options of ansible-playbook, separated by spaces,
# e.g. ARGS="-e docker_upgrade=true".
ARGS="${ARGS:-}"
# The secrets of one server, encrypted, never committed.
ANSIBLE_SECRETS_DIR="ansible/secrets"

# Git Bash: the paths of the container are left as they are.
export MSYS_NO_PATHCONV=1

# Prints a path as Docker wants it: C:/… under Git Bash.
#
# @param string $1 Path
host_path () {
  if command -v cygpath >/dev/null; then cygpath -am "$1"; else realpath "$1"; fi
}

# Stops unless SERVER is a server of the inventory.
#
# @param string $1 Command, for the message
require_server () {
  SERVER="${SERVER:-}"
  local known
  known="$(sed -nE 's/^    ([a-z0-9][a-z0-9-]*):.*/\1/p' "ansible/$ANSIBLE_INVENTORY_FILE" | paste -sd' ')"
  [[ $SERVER =~ ^[a-z0-9][a-z0-9-]*$ ]] && [[ " $known " == *" $SERVER "* ]] \
    || die "$1 : SERVER=<serveur> attendu, parmi : $known (ansible/$ANSIBLE_INVENTORY_FILE)"
}

# Prints the address of SERVER, read in the inventory.
server_address () {
  awk -v s="    $SERVER:" '$0 == s { on = 1; next } on && $1 == "ansible_host:" { print $2; exit }' \
    "ansible/$ANSIBLE_INVENTORY_FILE"
}

# Builds the image of the tool (seconds when nothing changed).
build_image () {
  command -v "$ANSIBLE_ENGINE" >/dev/null || die "ansible : $ANSIBLE_ENGINE introuvable"
  info "Préparation de l'outil (quelques minutes la première fois)…"
  "$ANSIBLE_ENGINE" build -q -t "$ANSIBLE_IMAGE" ansible >/dev/null \
    || die "ansible : l'image de l'outil ne se construit pas (Docker démarré ?)"
}

# Runs a command in the container. Its home is in memory: the SSH key and the
# decrypted secrets are never written on a disk.
#
# @param string $@ Extra arguments of docker run, --, then the command
ansible_run () {
  local args=(--rm --tmpfs /root:mode=700 -v "$(host_path ansible):/ansible:ro")
  if [ -t 0 ] && [ -t 1 ]; then args+=(-it); else args+=(-i); fi
  # shellcheck disable=SC2206 # words on purpose
  args+=($ANSIBLE_ENGINE_ARGS)
  if [ -n "${ANSIBLE_VAULT_PASSWORD_FILE:-}" ]; then
    args+=(-v "$(host_path "$ANSIBLE_VAULT_PASSWORD_FILE"):/run/in/vault-password:ro")
  fi
  while [ "$1" != -- ]; do args+=("$1"); shift; done
  shift
  "$ANSIBLE_ENGINE" run "${args[@]}" "$ANSIBLE_IMAGE" "$@"
}

# Prints the SSH key that opens SERVER: SSH_KEY, else the first existing one
# among those ssh would use. Only its path: it is never read here.
ssh_key () {
  local file
  if [ -n "${SSH_KEY:-}" ]; then
    [ -f "$SSH_KEY" ] || die "ansible : SSH_KEY=$SSH_KEY introuvable"
    printf '%s\n' "$SSH_KEY"
    return 0
  fi
  while read -r file; do
    file="${file/#\~/$HOME}"
    [ -f "$file" ] && { printf '%s\n' "$file"; return 0; }
  done < <(ssh -G "$1" 2>/dev/null | sed -n 's/^identityfile //p')
  die "ansible : aucune clé SSH trouvée → SSH_KEY=<chemin de la clé privée>"
}

# Runs the playbook on SERVER.
#
# @param string $1 Command, for the messages
# @param string $@ ansible-playbook options
run_playbook () {
  local name="$1" address key known_hosts secrets mounts=() options=()
  shift
  address="$(server_address)"
  [ -n "$address" ] || die "$name : pas d'adresse (ansible_host) pour $SERVER"
  key="$(ssh_key "$address")" || exit 1

  # Mandatory: who answers must be the server, not someone in between.
  known_hosts="${SSH_KNOWN_HOSTS:-$HOME/.ssh/known_hosts}"
  if ! ssh-keygen -F "$address" -f "$known_hosts" >/dev/null 2>&1; then
    die "$name : $address est inconnu de ce poste ($known_hosts).
  S'y connecter une fois à la main, et comparer l'empreinte affichée avec celle que
  donne l'hébergeur (console du VPS : ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub) :
    ssh ubuntu@$address      (ou root@$address, selon l'hébergeur)"
  fi

  mounts+=(-v "$(host_path "$key"):/run/in/ssh-key:ro" -v "$(host_path "$known_hosts"):/run/in/known_hosts:ro")
  secrets="$ANSIBLE_SECRETS_DIR/$SERVER.yml"
  if [ -f "$secrets" ]; then
    # Only the name of the file: no value among the arguments.
    options+=(-e "@secrets/$SERVER.yml")
    if [ -n "${ANSIBLE_VAULT_PASSWORD_FILE:-}" ]; then
      options+=(--vault-password-file /root/vault-password)
    else
      options+=(--ask-vault-pass)
    fi
  else
    info "Pas de secrets pour $SERVER ($secrets) : make ansible@secrets SERVER=$SERVER"
    options+=(-e secrets_missing=true)
  fi
  build_image
  # shellcheck disable=SC2086 # words on purpose
  ansible_run "${mounts[@]}" -- \
    ansible-playbook -i "$ANSIBLE_INVENTORY_FILE" --limit "$SERVER" --diff "${options[@]}" "$@" $ARGS site.yml
}
