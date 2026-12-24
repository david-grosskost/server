#!/usr/bin/env bash
# Tries the installation for real, on the very machine that runs it: only in
# GitHub Actions, where it is new each time and thrown away. It changes the
# users, SSH, the firewall and Docker: refused anywhere else. In two parts,
# which the CI runs at the same time on two machines:
# - ssh: a server that opens as root (Hostinger): its check, the account
#   ubuntu, the hardening of SSH refused, undone, then done, and ufw;
# - install: the whole installation, then what must stay as it is.
#
# @usage make ansible@smoke PART=ssh|install
set -euo pipefail

if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
  printf 'ansible@smoke : réservé aux machines jetables de GitHub Actions (il réinstalle la machine)\n' >&2
  exit 1
fi

cd "$(dirname "$0")/../../.."
PART="${PART:-}"
case $PART in ssh|install) ;; *) printf 'ansible@smoke : PART=ssh ou PART=install\n' >&2; exit 1 ;; esac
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


# Runs a make command, its output shown and kept in $W/<name>.log.
#
# @param string $1 Name
# @param string $@ make target and variables
tool () {
  local log="$W/$1.log" status=0
  shift
  make --no-print-directory "$@" > "$log" 2>&1 || status=$?
  cat "$log"
  return "$status"
}
# Stops unless a log has a text, or unless it does not.
has () { grep -qF -- "$2" "$W/$1.log" || fail "$1 : « $2 » attendu"; }
unchanged () { grep -qE '^vps-essai .* changed=0 .* failed=0 ' "$W/$1.log" || fail "$1 : rien ne devait changer"; }

# Every file of the system and its date, the rules, the services, the
# containers: two states are the same when nothing was changed. Left out: what
# changes by itself (temporary files of Ansible, data of the services).
state () {
  sudo find /etc /home /root /srv /usr/local/bin /usr/local/sbin /var/lib/systemd/linger \
    \( -path /home/runner -o -name .ansible -o -path '/srv/*/data' -o -path /srv/backups \) -prune \
    -o -type f -printf '%p %s %m %u %g %T@ %C@\n' 2>/dev/null | sort
  dpkg -l | awk '{ print $1, $2, $3 }'
  getent passwd; getent group
  sudo ufw show added 2>/dev/null || true
  sudo iptables -S 2>/dev/null || true
  sudo systemctl list-unit-files --no-pager --no-legend | grep -v transient | sort
  hostname
  ! command -v docker >/dev/null || sudo docker ps -a --no-trunc --format '{{.ID}} {{.Names}} {{.CreatedAt}}' | sort
}
same_state () { diff "$W/$1" "$W/$2" || fail "$3"; }
opens () { ssh -i "$SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o UserKnownHostsFile="$SSH_KNOWN_HOSTS" "$1@127.0.0.1" true 2>/dev/null; }

title "Décor : une clé SSH, un serveur SSH ouvert à root"
ssh-keygen -q -t ed25519 -N "" -C essai-poste -f "$SSH_KEY"
[ -x /usr/sbin/sshd ] || sudo apt-get install -y -qq openssh-server >/dev/null
sudo install -d -m 700 /root/.ssh
sudo install -m 600 "$SSH_KEY.pub" /root/.ssh/authorized_keys
sudo systemctl start ssh
printf '127.0.0.1 %s\n' "$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)" > "$SSH_KNOWN_HOSTS"
opens root || fail "décor : root ne s'ouvre pas"
# As new: without Docker, nor the web servers that hold the ports 80 and 443.
sudo systemctl disable -q --now apache2 nginx 2>/dev/null || true
sudo systemctl stop docker.socket docker containerd
mapfile -t packages < <(dpkg-query -W -f '${Package}\n' 'docker*' 'moby*' 'containerd*' 2>/dev/null || true)
sudo apt-get purge -y -qq "${packages[@]}" >/dev/null
sudo rm -rf /etc/docker /var/lib/docker /var/lib/containerd /etc/apt/sources.list.d/docker.* /etc/apt/keyrings/docker.*
! command -v docker >/dev/null || fail "décor : Docker encore là ($(command -v docker))"
hardening=/etc/ssh/sshd_config.d/10-durcissement.conf
QUICK="-e system_upgrade=false"

if [ "$PART" = ssh ]; then
  title "Vérification d'un serveur neuf : va au bout, ne change rien"
  state > "$W/new-before"
  tool check-new ansible@check
  state > "$W/new-after"
  same_state new-before new-after "la vérification a changé un serveur neuf"
  has check-new "Écarts, qu'une installation corrigerait"
  has check-new "SSH durci"
  ok "Rien n'a changé"

  title "Ouvert en root : le compte ubuntu est créé, avec les clés de root"
  tool admin ansible@apply ARGS="--tags admin"
  opens ubuntu || fail "ubuntu ne s'ouvre pas"
  sudo -u ubuntu sudo -n true || fail "ubuntu n'a pas sudo"
  ok "ubuntu ouvert"

  title "Durcissement refusé sans clé autorisée"
  sudo sshd -T | tee "$W/sshd-before" >/dev/null
  keys=/home/ubuntu/.ssh/authorized_keys
  sudo cp -p "$keys" "$W/keys"
  sudo truncate -s 0 "$keys"
  ! tool no-key ansible@apply ARGS="--tags ssh" || fail "durcissement accepté sans clé"
  has no-key "aucune clé SSH autorisée"
  sudo test ! -e "$hardening" || fail "fichier de durcissement écrit sans clé"
  sudo cp -p "$W/keys" "$keys"
  ok "Refusé, rien d'écrit"

  title "Nouvelle connexion impossible : l'ancienne configuration revient seule"
  ! tool rollback ansible@apply ARGS="--tags ssh -e ssh_confirm_port=9 -e ssh_rollback_seconds=15" || fail "nouvelle connexion en échec acceptée"
  has rollback "SSH non confirmé"
  for _ in $(seq 25); do sudo test -e "$hardening" || break; sleep 1; done
  sudo test ! -e "$hardening" || fail "l'ancienne configuration n'est pas revenue"
  sudo sshd -T | tee "$W/sshd-after" >/dev/null
  same_state sshd-before sshd-after "la configuration SSH n'est pas celle d'avant"
  sleep 1
  opens root || fail "root ne s'ouvre plus après le retour"
  ok "Revenue"

  title "Système, SSH et pare-feu"
  tool apply ansible@apply ARGS="--tags system,ssh,firewall $QUICK"
  ! opens root || fail "root s'ouvre encore"
  opens ubuntu || fail "ubuntu ne s'ouvre plus"
  [ "$(hostname)" = vps-essai ] || fail "nom de la machine"
  sleep 3
  ! systemctl is-active -q srv-ssh-rollback.timer || fail "le retour automatique est resté programmé"
  sudo test -e "$hardening" || fail "durcissement absent"
  # From another "machine": a network namespace, through the firewall.
  sudo ip netns add dehors
  sudo ip link add dehors0 type veth peer name dehors1
  sudo ip link set dehors1 netns dehors
  sudo ip addr add 10.99.0.1/24 dev dehors0 && sudo ip link set dehors0 up
  sudo ip netns exec dehors ip addr add 10.99.0.2/24 dev dehors1
  sudo ip netns exec dehors ip link set dehors1 up
  python3 -m http.server 9999 >/dev/null 2>&1 &
  sleep 1
  sudo ip netns exec dehors timeout 5 bash -c '</dev/tcp/10.99.0.1/22' || fail "SSH fermé par le pare-feu"
  ! sudo ip netns exec dehors timeout 3 bash -c '</dev/tcp/10.99.0.1/9999' 2>/dev/null || fail "port 9999 ouvert"
  ok "root refusé, ubuntu ouvert, pare-feu actif"

  title "Second passage, avec une clé et une règle inconnues : rien ne change"
  ssh-keygen -q -t ed25519 -N "" -C cle-inconnue -f "$W/unknown"
  cat "$W/unknown.pub" | sudo tee -a "$keys" >/dev/null
  sudo ufw allow 8443/tcp >/dev/null
  tool again ansible@apply ARGS="--tags admin,system,ssh,firewall $QUICK"
  unchanged again
  has again "ufw allow 8443/tcp"
  sudo grep -q cle-inconnue "$keys" || fail "clé inconnue retirée"
  sudo ufw show added | grep -q 8443/tcp || fail "règle inconnue retirée"
  ok "Gardées"
  exit 0
fi

title "Installation"
STEPS="--tags admin,system,ssh,firewall,docker,srv"
tool apply ansible@apply ARGS="$STEPS"
sudo -u ubuntu docker run --rm busybox:1.37.0 true || fail "ubuntu n'a pas accès à Docker"
[ "$(sudo docker info -f '{{.LoggingDriver}}')" = json-file ] || fail "journaux de Docker"
dpkg -s docker-ce >/dev/null || fail "Docker ne vient pas de son dépôt"
[ "$(stat -c %U /srv/server /srv/reverse-proxy /srv/suitecrm | paste -sd' ')" = "ubuntu ubuntu deploy" ] || fail "propriétaires de /srv"

title "Second passage : rien ne change"
tool again ansible@apply ARGS="$STEPS"
unchanged again
