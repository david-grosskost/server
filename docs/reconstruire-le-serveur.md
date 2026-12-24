# Reconstruire le serveur

> **Le plus simple** : `make ansible@apply SERVER=…`, depuis ton PC, fait les étapes 2 à 6, l'essentiel
> de la 8 et la 10 ([Installer ou vérifier un serveur avec Ansible](ansible.md), avec le détail
> [étape par étape](ansible.md#ce-qui-est-automatisé)). Cette page garde la procédure à la main : pour
> comprendre, ou si Ansible ne peut pas servir.

Ce qu'il faut faire pour remonter un VPS neuf jusqu'à des instances SuiteCRM restaurées,
par exemple après la perte du serveur. Tout ce qui est dans `/srv` vient des dépôts et des
sauvegardes ; cette page couvre **le reste** : système, utilisateurs, SSH, Docker, pare-feu,
GitHub et DNS. Les étapes 1 à 8 servent aussi à préparer un serveur de plus.

| Élément | État actuel |
|---|---|
| Système | Ubuntu 26.04 LTS (VPS OVHcloud, 4 vCores, 8 Go), mises à jour de sécurité automatiques |
| Utilisateurs | `ubuntu` (administration, `sudo`, groupe `docker`) ; `deploy` (déploiements de la CI, groupe `docker`, sans `sudo`) |
| SSH | port 22, clés uniquement, pas de connexion `root` |
| Pare-feu de l'hôte | `ufw` : SSH, 80 et 443 |
| Docker | Docker CE 29 et Compose 5, du dépôt officiel de Docker ; journaux des conteneurs limités à 3 × 10 Mo |
| Services `srv-*`, partout | `srv-backup.timer` (sauvegarde, 3 h 30), `srv-firewall` (SMTP sortant), `srv-docker-prune.timer` (nettoyage, dimanche), `srv-monitoring-collect.timer` et `srv-monitoring-backups.timer` (surveillance) |
| Services `srv-*`, selon le rôle | `srv-monitoring-witness.timer` (centre de la surveillance), `srv-standby.timer` (envoie des copies de secours), `srv-standby-prepare.timer` (en reçoit) |

## 0. Ce qui doit exister hors du serveur

Sans ces éléments, la reconstruction est impossible ou incomplète. À garder dans le
gestionnaire de mots de passe :

| Élément | Où il sert |
|---|---|
| **Le mot de passe restic** (`/srv/server/secrets/restic-password`) | relire les sauvegardes : sans lui, elles sont illisibles |
| Les identifiants de l'API OVH (Application key, secret, consumer key) | certificat `*.david-grosskost.fr` (reverse-proxy) |
| L'adresse de signal Healthchecks.io du contrôle `srv-backup` | alerte de la sauvegarde nocturne |
| L'adresse de signal Healthchecks.io du contrôle `srv-monitoring`, le mot de passe d'application Gmail | témoin extérieur et e-mails de la surveillance |
| La clé SSH privée de chaque poste | se connecter au serveur |

> **Limite** : les sauvegardes sont sur le disque du serveur. Si le VPS est perdu, elles le
> sont aussi. **Les prods, elles, ont une copie sur leur serveur de secours**
> ([Copie de secours](secours.md)) : commencer par [basculer](secours.md#basculer) dessus,
> puis reconstruire. Les démos se recréent.

## 1. Commander le VPS

Chez OVHcloud : **Ubuntu 26.04 LTS**, avec la clé SSH publique du poste. On se connecte
en `ubuntu` :

```bash
ssh ubuntu@<nouvelle-adresse>
```

## 2. Système

```bash
sudo apt update && sudo apt full-upgrade -y
sudo apt install -y git make unattended-upgrades
sudo dpkg-reconfigure -f noninteractive unattended-upgrades   # mises à jour de sécurité automatiques
sudo hostnamectl set-hostname vps-david-grosskost
```

## 3. SSH

Les clés des autres postes, dans `~/.ssh/authorized_keys` de `ubuntu` (une par ligne,
nommées d'après le poste : `pc-fixe-perso`, `pc-dell-pro`…). Puis, **en gardant la session
ouverte** jusqu'à ce qu'une nouvelle connexion ait réussi :

```bash
sudo tee /etc/ssh/sshd_config.d/10-durcissement.conf >/dev/null <<'CONF'
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
CONF
sudo sshd -t && sudo systemctl reload ssh
```

## 4. Pare-feu de l'hôte

SSH en premier, sinon la session se coupe :

```bash
sudo ufw allow OpenSSH && sudo ufw allow 80/tcp && sudo ufw allow 443/tcp
sudo ufw enable
```

## 5. Docker

Depuis le dépôt officiel de Docker (pas le paquet `docker.io` d'Ubuntu), en suivant
https://docs.docker.com/engine/install/ubuntu/. Puis :

```bash
sudo usermod -aG docker ubuntu
sudo tee /etc/docker/daemon.json >/dev/null <<'JSON'
{
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  }
}
JSON
sudo systemctl restart docker
```

Se déconnecter et se reconnecter, puis vérifier : `docker ps` sans `sudo`.

## 6. `/srv` et l'utilisateur `deploy`

```bash
sudo mkdir -p /srv/reverse-proxy /srv/server /srv/suitecrm   # et /srv/suite-manager, s'il l'accueille
sudo chown ubuntu: /srv/reverse-proxy /srv/server
sudo adduser --disabled-password --gecos "" deploy
sudo usermod -aG docker deploy
sudo chown deploy: /srv/suitecrm
```

La CI se connecte en `deploy` avec une clé à part (`github-actions-deploy@suitecrm-core`),
dont la partie privée est le secret `DEPLOY_SSH_KEY` du dépôt suitecrm-core. On remet sa
partie publique, avec l'option `restrict` (pas de redirection de ports, pas de terminal
interactif) :

```bash
sudo install -d -m 700 -o deploy -g deploy /home/deploy/.ssh
echo 'restrict ssh-ed25519 AAAA… github-actions-deploy@suitecrm-core' \
  | sudo tee /home/deploy/.ssh/authorized_keys >/dev/null
sudo chown deploy: /home/deploy/.ssh/authorized_keys && sudo chmod 600 /home/deploy/.ssh/authorized_keys
```

La partie publique est dans le gestionnaire de mots de passe, ou se recalcule depuis la
privée (`ssh-keygen -y -f <clé>`). Si elle est perdue : générer une nouvelle paire
(`ssh-keygen -t ed25519 -C github-actions-deploy@suitecrm-core`), mettre la privée dans
le secret `DEPLOY_SSH_KEY` et la publique ici, sur **chaque** serveur : celle du core les
ouvre tous.

Chaque client a aussi sa propre clé dans ce fichier. Les remettre avec le workflow
« Autoriser une clé » de suitecrm-core
([devkit, Clés de déploiement des clients](https://github.com/david-grosskost/suitecrm-devkit/blob/main/docs/workflows.md#clés-de-déploiement-des-clients)).

## 7. DNS et GitHub, si l'adresse a changé

1. **DNS** (zone OVH), pas d'AAAA :
   - l'enregistrement du serveur (ex. `vps-ovh.david-grosskost.fr`) pointe vers la nouvelle
     adresse ;
   - l'enregistrement `A *.david-grosskost.fr` aussi, pour le VPS OVH ;
   - l'adresse d'une instance de client est réécrite à son prochain déploiement.
2. **GitHub**, variables Actions du dépôt suitecrm-core et de chaque dépôt client présent sur
   ce serveur :
   - `DEPLOY_KNOWN_HOSTS` : la clé du nouveau serveur, sinon la CI refuse de s'y connecter.
     Depuis un poste :

     ```bash
     ssh-keyscan -t ed25519 <nom-du-serveur>
     ```

   - `DEPLOY_HOST` (dans l'environnement `production` ou `staging` pour un client) :
     seulement si le nom du serveur change.
3. **Suite Manager** : la même clé sur la fiche du serveur, **Hébergement › Serveurs**.

VPS réinstallé avec la même adresse : la clé du serveur est quand même nouvelle, donc 2 et 3
restent à faire.

## 8. Reverse-proxy, puis ce dépôt

```bash
git clone https://github.com/david-grosskost/reverse-proxy.git /srv/reverse-proxy
cd /srv/reverse-proxy && make app@install APP_ENV=prod ACME_DOMAIN=david-grosskost.fr ACME_DNS_PROVIDER=ovh   # demande les identifiants OVH

git clone https://github.com/david-grosskost/server.git /srv/server
cd /srv/server && make app@install
```

`make app@install` demande l'adresse Healthchecks.io, et le mot de passe restic quand les
anciennes sauvegardes ont été remises dans `/srv/backups/restic` **avant** de le lancer :
elles restent alors lisibles. Sans dépôt existant, un nouveau mot de passe est généré :
le copier dans le gestionnaire de mots de passe.

Puis `make sudo@install`, et la [copie de secours](secours.md#mise-en-place) si le serveur
accueille des prods ou reçoit des copies.

La surveillance vient ensuite, une fois le reverse-proxy et le pare-feu SMTP en place :

```bash
cd /srv/server && make monitoring@install && make monitoring@alert
```

Avec `secrets/` et `.env` restaurés, Entrée garde chaque réglage, et les autres serveurs
continuent d'envoyer sans rien changer. Sinon, refaire l'identifiant de chacun et le jeton du
Suite Manager (voir [Surveillance](surveillance.md#installation)). Les anciennes mesures et les
anciens journaux ne sont pas sauvegardés : Grafana repart vide, et `make monitoring@token`
recrée le jeton.

Le Suite Manager, s'il était sur ce serveur :
[sa mise en production](https://github.com/david-grosskost/suite-manager/blob/main/docs/production.md).

## 9. Les instances SuiteCRM

| Instance | Comment la remettre |
|---|---|
| Prod reprise par son serveur de secours | [Revenir sur le serveur d'origine](secours.md#revenir-sur-le-serveur-dorigine) |
| Prod dont la sauvegarde a été remise dans `/srv/backups/restic` | `make backup@restore INSTANCE=<instance> SNAPSHOT=<id>` ([Sauvegardes](sauvegardes.md#restaurer-une-instance)) |
| Staging d'un client | « Préparer le staging », sur la fiche du client dans le Suite Manager |
| Démo d'un prospect | la recréer dans le Suite Manager ; ce qui y était saisi est perdu |
| `demo-core` | dépôt suitecrm-core → Actions → **Deploy** → Run workflow, « Use workflow from » sur le tag de la dernière version, environnement `demo`. Puis **Seed** pour les données de démo |

## 10. Vérifier

```bash
systemctl list-timers 'srv-*' --no-pager   # sauvegarde et nettoyage programmés
systemctl is-active srv-firewall           # active
make -C /srv/server firewall@test          # démo refusée, prod joignable
make -C /srv/server monitoring@status      # serveurs et sites vus par la surveillance
make -C /srv/server backup@run             # une sauvegarde complète, et le signal Healthchecks.io
docker ps --format '{{.Names}}  {{.Status}}'
```

Et dans un navigateur : https://demo-core.david-grosskost.fr (cadenas, page de connexion),
puis https://mail-demo-core.david-grosskost.fr (mot de passe demandé).
