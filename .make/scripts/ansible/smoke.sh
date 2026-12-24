#!/usr/bin/env bash
# Tries the installation for real, on the very machine that runs it: only in
# GitHub Actions, where it is new each time and thrown away. It changes the
# users, SSH, the firewall and Docker: refused anywhere else.
#
# @usage make ansible@smoke
set -euo pipefail

if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
  printf 'ansible@smoke : réservé aux machines jetables de GitHub Actions (il réinstalle la machine)\n' >&2
  exit 1
fi

cd "$(dirname "$0")/../../.."
W="$RUNNER_TEMP/ansible-smoke"
mkdir -p "$W"
export SERVER=vps-essai CONFIRM=vps-essai
export ANSIBLE_INVENTORY_FILE=tests/inventory.yml
# Podman runs the tool: Docker is removed from this machine, then installed.
export ANSIBLE_ENGINE=podman ANSIBLE_ENGINE_ARGS="--network host"
export SSH_KEY="$W/key" SSH_KNOWN_HOSTS="$W/known_hosts"

title () { printf '\n\033[1;35m== %s\033[0m\n' "$*"; }
ok () { printf '  \033[32m✔\033[0m %s\n' "$*"; }
fail () { printf '::error::%s\n' "$*"; exit 1; }

title "Décor : une clé SSH, un serveur SSH ouvert à root"
ssh-keygen -q -t ed25519 -N "" -C essai-poste -f "$SSH_KEY"
sudo apt-get install -y -qq openssh-server >/dev/null
sudo install -d -m 700 /root/.ssh
sudo install -m 600 "$SSH_KEY.pub" /root/.ssh/authorized_keys
sudo systemctl start ssh
printf '127.0.0.1 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" > "$SSH_KNOWN_HOSTS"

title "Connexion"
make ansible@check | tee "$W/connexion.log"
grep -q "BILAN de vps-essai (vérification" "$W/connexion.log" || fail "pas de bilan"
ok "Vérification possible en root, sans secrets"
