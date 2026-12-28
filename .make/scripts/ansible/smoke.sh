#!/usr/bin/env bash
# Tries the installation for real, on the very machine that runs it: only in
# GitHub Actions, where it is new each time and thrown away. It changes the
# users, SSH, the firewall and Docker: refused anywhere else. In four
# parts, which the CI runs at the same time on as many machines:
# - ssh: a server that opens as root (Hostinger): its check, the account
#   ubuntu, the hardening of SSH refused, undone, then done, and ufw;
# - upgrade: the full update of a new system, long, tried apart;
# - install: the whole installation, then what must stay as it is;
# - logs: the whole installation, then the limit of the logs put on it.
#
# @usage make ansible@smoke PART=ssh|upgrade|install|logs
set -euo pipefail

if [ "${GITHUB_ACTIONS:-}" != true ] || [ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
  printf 'ansible@smoke : réservé aux machines jetables de GitHub Actions (il réinstalle la machine)\n' >&2
  exit 1
fi

cd "$(dirname "$0")/../../.."
PART="${PART:-}"
case $PART in ssh|upgrade|install|logs) ;; *) printf 'ansible@smoke : PART=ssh, upgrade, install ou logs\n' >&2; exit 1 ;; esac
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
  # The time of each line, to see what is long.
  make --no-print-directory "$@" 2>&1 | tee "$log" | awk '{ print strftime("%T"), $0; fflush() }' || status=$?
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
    \( -path /home/runner -o -path /root/.docker -o -name .ansible -o -path '/srv/*/data' -o -path /srv/backups \) -prune \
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
# The connections as root, accepted or refused, that the SSH server has seen
# since the last call.
root_tries () {
  sudo journalctl --sync
  sudo journalctl --no-pager -q -u ssh --cursor-file="$W/ssh-cursor" | tee "$W/ssh-journal" >/dev/null
  grep -iE 'for root|user root|root login' "$W/ssh-journal" || true
}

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

if [ "$PART" = upgrade ]; then
  # What GitHub adds to Ubuntu, and a VPS does not have: long to update, and
  # PHP does not stand the update of systemd.
  mapfile -t packages < <(dpkg-query -W -f '${Package}\n' 'php*' 'libapache2*' 'apache2*' 'nginx*' 'mysql*' 'postgresql*' 'firefox*' 2>/dev/null || true)
  sudo apt-get purge -y -qq "${packages[@]}" >/dev/null 2>&1 || fail "décor : logiciels de GitHub non retirés"
  title "Mise à jour complète d'un serveur neuf"
  tool upgrade ansible@apply ARGS="--tags system"
  has upgrade "Mise à jour complète du système"
  [ "$(apt-config shell V APT::Periodic::Unattended-Upgrade)" = "V='1'" ] || fail "mises à jour de sécurité non automatiques"
  tool upgraded ansible@apply ARGS="--tags system"
  unchanged upgraded
  exit 0
fi

title "Décor : dépôts, secrets et services inventés"
sudo mkdir -p /opt/essai && sudo chown "$USER": /opt/essai
sudo git config --system --add safe.directory '*'
# This very version of the repository, and the reverse proxy as it is, but
# for the registration of CrowdSec at its online service.
git init -q --bare -b main /opt/essai/server.git
git push -q /opt/essai/server.git HEAD:refs/heads/main
git clone -q https://github.com/david-grosskost/reverse-proxy.git "$W/reverse-proxy"
sed -i 's|^      COLLECTIONS: .*|&\n      DISABLE_ONLINE_API: "true"|' "$W/reverse-proxy/compose.yaml"
grep -q DISABLE_ONLINE_API "$W/reverse-proxy/compose.yaml" || fail "décor : compose.yaml du reverse-proxy a changé"
# A certificate made here, in place of the one of Let's Encrypt, which this
# machine trusts: without any, Traefik refuses every connection.
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=essai.test -addext "subjectAltName=DNS:*.essai.test" \
  -keyout "$W/reverse-proxy/traefik/prod/dynamic/essai-key.txt" -out "$W/reverse-proxy/traefik/prod/dynamic/essai.txt" 2>/dev/null
printf 'tls:\n  certificates:\n    - certFile: /etc/traefik/dynamic/env/essai.txt\n      keyFile: /etc/traefik/dynamic/env/essai-key.txt\n' \
  > "$W/reverse-proxy/traefik/prod/dynamic/essai.yml"
sudo cp "$W/reverse-proxy/traefik/prod/dynamic/essai.txt" /usr/local/share/ca-certificates/essai.crt
sudo update-ca-certificates >/dev/null 2>&1
echo "127.0.0.1 monitoring.essai.test" | sudo tee -a /etc/hosts >/dev/null
git -C "$W/reverse-proxy" add -A
git -C "$W/reverse-proxy" -c user.name=essai -c user.email=essai@essai.test commit -qam "test: offline"
git clone -q --bare "$W/reverse-proxy" /opt/essai/reverse-proxy.git

# Outside the machine, in a network namespace: a mail server that only greets,
# and the SSH of a standby server.
sudo ip netns add dehors
sudo ip link add dehors0 type veth peer name dehors1
sudo ip link set dehors1 netns dehors
sudo ip addr add 10.99.0.1/24 dev dehors0 && sudo ip link set dehors0 up
sudo ip netns exec dehors ip addr add 10.99.0.2/24 dev dehors1
sudo ip netns exec dehors ip link set dehors1 up
sudo ip netns exec dehors ip link set lo up
sudo ip netns exec dehors ip route add default via 10.99.0.1
cat > /opt/essai/mail.py <<'PY'
import socketserver, time
class Mail(socketserver.BaseRequestHandler):
    def handle(self):
        self.request.sendall(b"220 essai ESMTP\r\n")
        time.sleep(5)
socketserver.ThreadingTCPServer.allow_reuse_address = True
socketserver.ThreadingTCPServer(("10.99.0.2", 587), Mail).serve_forever()
PY
sudo ip netns exec dehors python3 /opt/essai/mail.py >/dev/null 2>&1 &
ssh-keygen -q -t ed25519 -N "" -f /opt/essai/host-key
sudo chown root: /opt/essai/host-key && sudo chmod 600 /opt/essai/host-key
printf 'Port 22\nListenAddress 10.99.0.2\nHostKey /opt/essai/host-key\nPidFile none\nUsePAM yes\nPasswordAuthentication no\nSubsystem sftp internal-sftp\n' > /opt/essai/sshd_config
sudo ip netns exec dehors /usr/sbin/sshd -D -E /opt/essai/sshd.log -f /opt/essai/sshd_config >/dev/null 2>&1 &
for _ in $(seq 10); do ssh-keyscan -t ed25519 10.99.0.2 2>/dev/null | grep -q ed25519 && break; sleep 1; done
ssh-keyscan -t ed25519 10.99.0.2 2>/dev/null | grep -q ed25519 \
  || { sudo cat /opt/essai/sshd.log; fail "décor : le SSH du serveur de secours ne répond pas"; }
# Healthchecks.io: keeps the signals received.
cat > /opt/essai/pings.py <<'PY'
import http.server
class Ping(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length") or 0))
        open("/opt/essai/pings", "a").write(self.path + "\n")
        self.send_response(200); self.end_headers()
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", 9998), Ping).serve_forever()
PY
python3 /opt/essai/pings.py >/dev/null 2>&1 &

# Every value below is looked for in what is shown and in the journal.
ssh-keygen -q -t ed25519 -N "" -C github-actions-deploy@essai -f "$W/deploy"
ssh-keygen -q -t ed25519 -N "" -C "standby vps-ami" -f "$W/ami"
hidden () { printf 'SECRET%s%s' "$1" "$(openssl rand -hex 12)" | tee -a "$W/hidden"; printf '\n' >> "$W/hidden"; }
cat > ansible/secrets/clair-essai.yml <<YAML
admin_authorized_keys: ["$(cat "$SSH_KEY.pub")"]
deploy_authorized_keys: ["$(cat "$W/deploy.pub")"]
acme_ovh_application_key: $(hidden a)
acme_ovh_application_secret: $(hidden b)
acme_ovh_consumer_key: $(hidden c)
restic_password: $(hidden d)
healthcheck_backup: http://127.0.0.1:9998/$(hidden e)
healthcheck_monitoring: http://127.0.0.1:9998/$(hidden f)
healthcheck_standby: http://127.0.0.1:9998/$(hidden g)
monitoring_email: equipe@essai.test
monitoring_smtp_user: surveillance@essai.test
monitoring_smtp_password: $(hidden h)
standby_receive_secrets:
  vps-ami: {key: "$(cat "$W/ami.pub")", password: $(hidden i)}
failover_ovh_application_key: $(hidden j)
failover_ovh_application_secret: $(hidden k)
failover_ovh_consumer_key: $(hidden l)
YAML
hidden vault > "$W/vault-password"
export ANSIBLE_VAULT_PASSWORD_FILE="$W/vault-password"
ANSIBLE_EDITOR="cp /ansible/secrets/clair-essai.yml" tool secrets ansible@secrets
rm ansible/secrets/clair-essai.yml
head -n 1 ansible/secrets/vps-essai.yml | grep -q 'ANSIBLE_VAULT;' || fail "secrets non chiffrés"
[ -z "$(git status --porcelain)" ] || fail "les secrets ne sont pas ignorés par Git"

# No made-up secret in what was shown, nor in the journal.
no_secret () {
  local value file
  title "Aucun secret dans les sorties, ni dans le journal de la machine"
  sudo journalctl --no-pager 2>/dev/null | tee "$W/journal" >/dev/null
  [ "$(wc -l < "$W/hidden")" -ge 13 ] || fail "décor : secrets d'essai absents de la liste"
  while read -r value; do
    for file in "$W"/*.log "$W/journal"; do
      ! grep -qF "$value" "$file" || fail "secret ${value:0:7}… trouvé dans ${file##*/}"
    done
  done < "$W/hidden"
  ok "Aucun"
}

title "Installation complète"
tool apply ansible@apply ARGS="$QUICK"
wrong () {
  grep '✘' "$W/$1.log" | grep -vE "${2:-^$}" || return 1
  sudo journalctl --no-pager -n 60 -u 'srv-*'
}
! wrong apply 'Copie de secours vers' || fail "vérification finale"
has apply "make standby@authorize FROM=vps-essai"
sudo -u ubuntu docker ps >/dev/null || fail "ubuntu n'a pas accès à Docker"
[ "$(sudo docker info -f '{{.LoggingDriver}}')" = json-file ] || fail "journaux de Docker"
dpkg -s docker-ce >/dev/null || fail "Docker ne vient pas de son dépôt"
[ "$(stat -c %U /srv/server /srv/reverse-proxy /srv/suitecrm | paste -sd' ')" = "ubuntu ubuntu deploy" ] || fail "propriétaires de /srv"
sudo grep -q '^restrict ssh-ed25519 .* github-actions-deploy@essai$' /home/deploy/.ssh/authorized_keys || fail "clé de déploiement"
sudo -u deploy test -f /srv/server/secrets/restic-password || fail "deploy ne voit pas le mot de passe restic (sauvegarde avant déploiement)"
! sudo -u deploy cat /srv/server/secrets/restic-password >/dev/null 2>&1 || fail "deploy lit le mot de passe restic"
sudo -l -U deploy | grep -q instance/forget.sh || fail "règle sudo de deploy"
readable="$(sudo find /srv/server/secrets /srv/reverse-proxy/secrets -type f -perm /077 ! -name '*.pub' ! -name known-hosts)"
[ -z "$readable" ] || fail "secrets lisibles par d'autres : $readable"
grep -q "SECRETe" /opt/essai/pings || fail "pas de signal de la première sauvegarde"
# A site through the proxy and its WAF: Grafana.
site () { curl -s -m 5 "$@" https://monitoring.essai.test/api/health; }
# Traefik finds a new container a few seconds after its start.
site_answers () {
  local code="" start=$SECONDS
  while [ $((SECONDS - start)) -lt 45 ]; do
    code="$(site -o /dev/null -w '%{http_code}' || true)"
    [ "$code" != 200 ] || { printf '  Grafana répond (après %s s)\n' "$((SECONDS - start))"; return 0; }
    sleep 1
  done
  site -v || true; sudo ss -ltnp; sudo docker ps -a; sudo docker logs --tail 20 reverse-proxy-traefik
  fail "Grafana ne répond pas à travers le reverse-proxy (HTTP $code)"
}
site_answers
# The first run of the timers, right after the installation: the witness waits
# for the monitoring, and a standby server that has not said yes is no failure.
unit_runs () { sudo systemctl start "$1.service" || { sudo journalctl --no-pager -n 30 -u "$1"; fail "$1 en échec"; }; }
unit_runs srv-monitoring-witness
grep -q "SECRETf" /opt/essai/pings || fail "pas de signal du témoin de la surveillance"
sudo -u ubuntu make --no-print-directory -C /srv/server monitoring@backups FORCE=1 2>&1 | tee "$W/backups.log" \
  || fail "lecture des sauvegardes en échec avant l'accord du serveur de secours"
has backups "Copies gardées sur 10.99.0.2 : jamais lues"
ok "Installé"

if [ "$PART" = logs ]; then
  limits () { sudo docker ps -aq --filter "label=com.docker.compose.project=$1" | xargs sudo docker inspect -f '{{index .HostConfig.LogConfig.Config "max-size"}}/{{index .HostConfig.LogConfig.Config "max-file"}}' | sort -u; }
  option="--tags docker -e docker_settings=true"

  title "Décor : un serveur installé sans limite des journaux, avec une instance"
  sudo rm /etc/docker/daemon.json
  sudo systemctl restart docker
  sudo -u ubuntu make -C /srv/reverse-proxy app@restart >/dev/null 2>&1 || fail "décor : reverse-proxy"
  sudo -u ubuntu make -C /srv/server monitoring@update >/dev/null 2>&1 || fail "décor : surveillance"
  sudo docker run -d --name essai-app --label com.docker.compose.project=essai-client --restart unless-stopped busybox:1.37.0 sleep infinity >/dev/null
  instance="$(sudo docker inspect -f '{{.Id}}' essai-app)"
  [ "$(limits reverse-proxy) $(limits monitoring)" = "/ /" ] || fail "décor : la limite est encore là"

  title "Sans l'option : signalé, rien ne bouge"
  state > "$W/before"
  tool without ansible@apply ARGS="--tags docker"
  tool foresee ansible@check ARGS="$option"
  state > "$W/after"
  unchanged without
  has without 'make ansible@apply SERVER=vps-essai ARGS="--tags docker -e docker_settings=true"'
  has foresee "Réglages de Docker écrits (journaux limités)"
  has foresee "Docker redémarré avec ses réglages"
  has foresee "make app@restart"
  has foresee "make monitoring@update"
  has foresee "conteneurs non recréés : essai-client"
  same_state before after "sans l'option, ou en vérification, quelque chose a changé"
  ok "Rien n'a bougé, la vérification annonce tout"

  title "Une sauvegarde en cours : refusé"
  sudo mkdir -p /run/systemd/system/srv-backup.service.d
  printf '[Service]\nExecStartPre=/bin/sleep 300\n' | sudo tee /run/systemd/system/srv-backup.service.d/essai.conf >/dev/null
  sudo systemctl daemon-reload
  sudo systemctl start --no-block srv-backup.service
  sleep 1
  ! tool busy ansible@apply ARGS="$option" || fail "Docker redémarré pendant une sauvegarde"
  has busy "srv-backup est en cours"
  sudo test ! -e /etc/docker/daemon.json || fail "réglages écrits malgré le refus"
  sudo systemctl stop srv-backup.service
  # Stopped here, by the trial: not a failure of what follows.
  ! systemctl is-failed srv-backup.service || sudo systemctl reset-failed srv-backup.service
  sudo rm /run/systemd/system/srv-backup.service.d/essai.conf
  sudo systemctl daemon-reload
  ok "Refusé, rien d'écrit"

  title "Avec l'option : la limite est posée"
  tool limit ansible@apply ARGS="$option"
  has limit "conteneurs non recréés : essai-client. La limite viendra à leur prochain déploiement, pour chaque conteneur qu'il recrée"
  [ "$(limits reverse-proxy) $(limits monitoring)" = "10m/3 10m/3" ] || fail "limite des journaux absente"
  [ "$(sudo docker inspect -f '{{.Id}} {{.State.Status}}' essai-app)" = "$instance running" ] || fail "l'instance a été recréée, ou ne tourne plus"
  site_answers
  sudo -u ubuntu make --no-print-directory -C /srv/server firewall@test || fail "pare-feu SMTP"
  unit_runs srv-monitoring-witness
  failed="$(systemctl list-units --failed --no-legend --plain 'srv-*' | awk '{ print $1 }')"
  [ -z "$failed" ] || { sudo journalctl --no-pager -n 40 -u 'srv-*'; fail "en échec : $failed"; }
  ok "Posée, l'instance est restée la même"

  title "Second passage, avec l'option : rien ne change"
  state > "$W/before"
  tool again ansible@apply ARGS="$option"
  state > "$W/after"
  unchanged again
  same_state before after "le second passage a changé quelque chose"
  ok "Rien n'a changé"
  no_secret
  exit 0
fi

title "L'autre serveur accepte les copies : elles se mettent en place"
sudo -u ubuntu sh -c 'cd /srv/server/secrets/standby/10.99.0.2 && cat ssh-key.pub password' \
  | (cd /srv/server && sudo -u ubuntu env STANDBY_NAME=secours make standby@authorize FROM=vps-essai) >/dev/null
tool standby ansible@apply ARGS="--tags standby,verify"
! wrong standby || fail "vérification finale"
ok "Copies programmées"

title "Second passage, avec des changements faits à la main : rien ne change"
ssh-keygen -q -t ed25519 -N "" -C cle-de-client -f "$W/client"
sed 's/^/restrict /' "$W/client.pub" | sudo tee -a /home/deploy/.ssh/authorized_keys >/dev/null
sudo sed -i 's/^BACKUP_ENVIRONMENTS=.*/BACKUP_ENVIRONMENTS=all/; s/^STANDBY_EVERY=.*/STANDBY_EVERY=/' /srv/server/.env
sudo chown ubuntu: /srv/suitecrm
echo "# essai" | sudo tee -a /srv/reverse-proxy/README.md >/dev/null
started="$(sudo docker ps -q | xargs sudo docker inspect -f '{{.Name}} {{.State.StartedAt}}' | sort; systemctl show -P ActiveEnterTimestamp docker)"
state > "$W/before"
tool again ansible@apply ARGS="$QUICK"
state > "$W/after"
unchanged again
same_state before after "le second passage a changé quelque chose"
has again "BACKUP_ENVIRONMENTS=all (prévu : prod)"
! grep -q "STANDBY_EVERY=" "$W/again.log" || fail "réglage vide signalé, alors qu'il vaut sa valeur par défaut"
has again "/srv/reverse-proxy : modifié sur place"
has again "/srv/suitecrm appartient à ubuntu"
[ "$(stat -c %U /srv/suitecrm)" = ubuntu ] || fail "propriétaire d'un dossier existant changé"
[ "$started" = "$(sudo docker ps -q | xargs sudo docker inspect -f '{{.Name}} {{.State.StartedAt}}' | sort; systemctl show -P ActiveEnterTimestamp docker)" ] \
  || fail "Docker ou un conteneur a redémarré"
ok "Rien n'a changé, rien n'a redémarré"

title "Vérification d'un serveur installé, avec le Docker de la machine : ne change rien"
sudo systemctl disable -q --now srv-docker-prune.timer
sudo rm /etc/sudoers.d/srv-instance-forget
sudo sed -i '/^BACKUP_ENVIRONMENTS=/d; s/^STANDBY_HOST=.*/STANDBY_HOST=/' /srv/server/.env
# The engine of the tool is Docker, as on a PC: built before the comparison.
export ANSIBLE_ENGINE="$W/docker"
printf '#!/bin/sh\nexec sudo docker "$@"\n' > "$ANSIBLE_ENGINE" && chmod +x "$ANSIBLE_ENGINE"
state > "$W/before"
root_tries >/dev/null
tool check ansible@check
tries="$(root_tries)"
state > "$W/after"
same_state before after "la vérification a changé quelque chose"
has check "Règle sudo du compte deploy"
has check "✘ Nettoyage Docker"
has check "STANDBY_HOST= (prévu : 10.99.0.2)"
! grep -qE "BACKUP_ENVIRONMENTS=|STANDBY_EVERY=" "$W/check.log" || fail "réglage absent signalé, alors qu'il vaut sa valeur par défaut"
systemctl is-active -q srv-docker-prune.timer && fail "la vérification a remis un minuteur"
[ -z "$tries" ] || fail "la vérification a essayé root : $tries"
grep -q 'for ubuntu' "$W/ssh-journal" || fail "la connexion en ubuntu n'est pas dans le journal de SSH"
# The same search does see a refused try.
! opens root || fail "root s'ouvre sur un serveur installé"
[ -n "$(root_tries)" ] || fail "un essai en root ne se voit pas dans le journal de SSH"
ok "Les écarts sont vus, rien n'est corrigé, root n'est pas essayé"

title "Réparation de la surveillance : les réglages faits à la main restent"
sudo docker rm -f monitoring-loki >/dev/null
sudo sed -i 's/^MONITORING_EMAIL=.*/MONITORING_EMAIL=autre@essai.test/' /srv/server/.env
sudo cat /srv/server/.env | sort > "$W/env-before"
tool repair ansible@apply ARGS="--tags monitoring"
sudo cat /srv/server/.env | sort > "$W/env-after"
same_state env-before env-after "réglages du serveur remplacés"
sudo docker ps --format '{{.Names}}' | grep -qx monitoring-loki || fail "Loki n'est pas revenu"
ok "Réparée, .env intact"

no_secret
