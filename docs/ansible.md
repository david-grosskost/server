# Installer ou vérifier un serveur avec Ansible

Deux usages, depuis ton PC :

- **installer** un VPS Ubuntu neuf avec une seule commande, au lieu de la procédure à la main
  ([Reconstruire le serveur](reconstruire-le-serveur.md)) ;
- **vérifier** un serveur qui tourne : la liste de ce qui diffère, sans rien y changer.

[Ansible](https://docs.ansible.com/) est un programme qui se connecte à un serveur en SSH, compare
son état avec celui décrit dans des fichiers (ici, le dossier `ansible/`), et corrige les écarts.
Rien n'est à installer sur le serveur. Sur le PC, il tourne dans un conteneur Docker, préparé tout
seul à la première commande (quelques minutes).

## Les commandes

À lancer sur le PC, dans le dossier du dépôt `server` (`F:\projects\server`), Docker Desktop démarré.

| Commande | Rôle |
|---|---|
| `make ansible@check SERVER=vps-ovh` | vérifie : liste les écarts, ne change **rien** |
| `make ansible@apply SERVER=vps-ovh` | installe ; demande de taper le nom du serveur pour confirmer |
| `make ansible@secrets SERVER=vps-ovh` | crée ou modifie les secrets chiffrés de ce serveur |
| `make ansible@lint` | développement : contrôle les fichiers |
| `make ansible@smoke` | GitHub Actions seulement : essai complet, refusé ailleurs |

Les serveurs connus sont dans `ansible/inventory/hosts.yml`, leurs réglages dans
`ansible/host_vars/<serveur>.yml` (nom de la machine, rôle dans la surveillance, copie de secours).

## Vérifier un serveur existant

```bash
make ansible@check SERVER=vps-hostinger
```

Sans fichier de secrets, la vérification marche aussi. À la fin, un bilan :

| Rubrique | Ce que ça veut dire |
|---|---|
| **Écarts** | ce que `ansible@apply` corrigerait. « Aucun écart » : tout est comme prévu |
| **État du serveur** | une ligne par service : ✔ en ordre, ✘ à regarder |
| **À savoir** | ce qui diffère mais qui n'est **jamais** changé tout seul : clé ou règle de pare-feu inconnue, réglage différent (un réglage vide vaut sa valeur par défaut), dépôt pas à jour, redémarrage attendu |
| **Reste à faire à la main** | avec la commande exacte |

Un écart n'est pas toujours une erreur du serveur : le réglage prévu (`ansible/host_vars/`) peut être
faux ou dépassé. Dans ce cas, c'est lui qu'il faut corriger.

La vérification n'écrit rien d'autre sur le serveur que des fichiers de travail effacés aussitôt
(dossier `.ansible/tmp`), et les lignes habituelles du journal des connexions.

## Installer un serveur neuf

1. **Commander le VPS**, sous **Ubuntu 26.04 LTS**, avec ta clé SSH publique.
2. **DNS** : faire pointer son nom (ex. `vps-ovh.david-grosskost.fr`) vers sa nouvelle adresse
   ([étape 7 de la procédure](reconstruire-le-serveur.md#7-dns-et-github-si-ladresse-a-changé)).
3. **Se connecter une fois à la main**, pour que ton PC connaisse le serveur :

   ```bash
   ssh ubuntu@vps-ovh.david-grosskost.fr     # OVH
   ssh root@vps-hostinger.david-grosskost.fr # Hostinger
   ```

   Une empreinte s'affiche. La comparer avec celle de la console de l'hébergeur
   (`ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub`), puis répondre `yes`. VPS réinstallé, même
   nom : SSH refuse d'abord (« REMOTE HOST IDENTIFICATION HAS CHANGED »). Retirer l'ancienne
   empreinte avec `ssh-keygen -R <nom du serveur>`, puis recommencer.
4. **Remplir les secrets** (voir plus bas) : `make ansible@secrets SERVER=vps-ovh`. Sur un serveur
   neuf, seules les trois lignes `acme_ovh_…` sont obligatoires.
5. **Anciennes sauvegardes** à garder : les remettre dans `/srv/backups/restic` **avant**
   l'installation, et remplir `restic_password`.
6. **Installer** :

   ```bash
   make ansible@apply SERVER=vps-ovh
   ```

   Compter dix à vingt minutes. En cas d'arrêt : corriger, puis relancer la même commande, qui
   reprend où il faut.
7. **Suivre la liste « Reste à faire à la main »** du bilan, puis relancer
   `make ansible@check SERVER=vps-ovh` : il ne doit plus rester d'écart.

### Un nouveau nom de serveur

L'ajouter dans `ansible/inventory/hosts.yml`, puis créer `ansible/host_vars/<nom>.yml` sur le modèle
d'un autre. `server_hostname` doit être différent pour chaque serveur : les sauvegardes et les copies
de secours sont rangées par nom de machine.

## Les secrets

`make ansible@secrets SERVER=…` demande un mot de passe (12 caractères au moins, choisi la première
fois), puis ouvre le fichier dans l'éditeur `nano` : **Ctrl+O** puis Entrée pour enregistrer,
**Ctrl+X** pour quitter. Le modèle, `ansible/secrets/example.yml`, dit à quoi sert chaque ligne et où
trouver sa valeur.

- Le fichier `ansible/secrets/<serveur>.yml` est chiffré, et **ignoré par Git** : le dépôt est public.
  Il n'existe donc que sur ce PC : en garder une copie, et son mot de passe, dans le gestionnaire de
  mots de passe.
- En clair, il n'existe que dans la mémoire du conteneur. Les valeurs n'apparaissent ni à l'écran, ni
  dans les journaux du serveur.
- **Un secret déjà présent sur le serveur n'est jamais remplacé.** Pour en changer un, utiliser la
  commande habituelle sur le serveur (`make backup@alert`, `make monitoring@install`,
  `make cert@dns`…).

## Ce qui est automatisé

| Étape de [la procédure](reconstruire-le-serveur.md) | Automatisée ? |
|---|---|
| 0. Éléments hors du serveur | non : c'est toi qui les gardes ; ils se recopient dans les secrets |
| 1. Commander le VPS | non |
| 2. Système | oui. Mise à jour complète : serveur neuf seulement. Redémarrage : à la main |
| 3. SSH | oui, avec retour automatique |
| 4. Pare-feu de l'hôte | oui |
| 5. Docker | oui. Déjà installé : ni mis à jour, ni redémarré. Limite des journaux absente : [une option](#poser-la-limite-des-journaux-de-docker) |
| 6. `/srv` et `deploy` | oui, avec la clé de suitecrm-core. Clés des clients : workflow « Autoriser une clé » |
| 7. DNS et GitHub | non |
| 8. Reverse-proxy et ce dépôt | oui, avec sauvegardes, pare-feu SMTP, nettoyage Docker, règle `sudo` |
| 8. Surveillance | oui. Centre : reste `monitoring@agent`, `monitoring@token` et `monitoring@test`. Agent : il faut d'abord son mot de passe, créé sur le centre |
| 8. Copie de secours | en partie : l'accord de l'autre serveur se donne à la main |
| 8. Suite Manager | non : [sa propre procédure](https://github.com/david-grosskost/suite-manager/blob/main/docs/production.md) |
| 9. Instances SuiteCRM | non |
| 10. Vérifier | oui, sauf les pages à ouvrir dans un navigateur |

## Ce qui ne peut pas casser

Même lancé par erreur sur un serveur qui tourne, `ansible@apply` :

- **SSH** : refuse de durcir si `ubuntu` n'a aucune clé. Sinon, l'ancienne configuration revient
  toute seule après 2 minutes, sauf si une nouvelle connexion a réussi entre-temps. Les sessions
  ouvertes ne sont pas coupées ;
- **pare-feu, clés SSH** : ajoute, ne retire jamais. L'inconnu est signalé ;
- **Docker, système** : sans [option](#les-options), ne met rien à jour et ne redémarre rien si un
  conteneur tourne ;
- **`/srv`** : ne remplace aucun `.env`, secret, donnée ou sauvegarde, et ne met pas à jour un dépôt
  déjà là. Le `.env` du serveur l'emporte toujours sur les réglages prévus ici. Les scripts
  `make …@install` ne sont lancés que s'il manque quelque chose ;
- **nom de la machine** : changé sur un serveur neuf seulement.

### Les options

À ajouter à la commande, à un moment calme (les sites sont coupés quelques minutes) :

| Option | Effet |
|---|---|
| `ARGS="-e docker_upgrade=true"` | met Docker à jour : **tous les conteneurs redémarrent** |
| `ARGS="--tags docker -e docker_settings=true"` | limite les journaux des conteneurs, si `/etc/docker/daemon.json` est absent : **tous les conteneurs redémarrent** (voir plus bas) |
| `ARGS="-e system_upgrade=true"` | met tout le système à jour, Docker compris |
| `ARGS="-e system_reboot=true"` | redémarre le serveur, si une mise à jour l'attend |
| `ARGS="--tags ssh"` | une seule partie : `admin`, `system`, `ssh`, `firewall`, `docker`, `srv`, `proxy`, `server`, `monitoring`, `standby`, `verify` |

### Poser la limite des journaux de Docker

Sans `/etc/docker/daemon.json`, les journaux des conteneurs grossissent sans limite et peuvent finir
par remplir le disque. Le bilan le signale. Pour poser la limite (3 fichiers de 10 Mo par conteneur),
d'abord voir, puis faire, à un moment calme :

```bash
make ansible@check SERVER=vps-hostinger ARGS="--tags docker -e docker_settings=true"
make ansible@apply SERVER=vps-hostinger ARGS="--tags docker -e docker_settings=true"
```

1. Refus, sans rien toucher, si une sauvegarde, une copie de secours ou un nettoyage est en cours. Un
   déploiement, lui, n'est pas détecté : ne pas en lancer pendant ce temps.
2. Le fichier est écrit, seulement s'il est absent, puis Docker redémarre : **tous les sites sont
   coupés** un moment. Si Docker refuse le fichier, il est retiré et Docker repart comme avant.
3. Un conteneur garde les réglages qu'il avait à sa création : ceux du reverse-proxy
   (`make app@restart`) et de la surveillance (`make monitoring@update`) sont donc recréés, avec la
   version de ces dépôts présente sur le serveur. Les sites sont coupés une seconde fois, brièvement.
4. Tout ce qui tournait doit tourner de nouveau, avec le pare-feu SMTP : c'est vérifié.

Les instances SuiteCRM et le Suite Manager redémarrent, mais ne sont **jamais recréés** : le bilan les
nomme. La limite leur vient au prochain déploiement, pour chaque conteneur qu'il recrée. Celui dont
rien ne change, souvent la base de données, garde ses anciens réglages.

Interrompu : relancer la même commande, qui reprend où il faut.

Autre clé SSH que celle de `~/.ssh` : `SSH_KEY=<chemin> make ansible@check SERVER=…`

## Dépannage

| Message | Que faire |
|---|---|
| « est inconnu de ce poste » | se connecter une fois à la main (étape 3 de l'installation) |
| « n'accepte ni ubuntu ni root » | mauvaise clé : `SSH_KEY=<chemin>`. Vérifier que `ssh ubuntu@<serveur>` marche |
| « Host key verification failed » | le serveur n'a plus la même empreinte : réinstallé, ou ce n'est pas lui. Vérifier dans la console de l'hébergeur avant `ssh-keygen -R <serveur>` |
| « sudo demande un mot de passe » | remplir `sudo_password` dans les secrets. Les scripts, eux, ont besoin d'un `sudo` sans mot de passe pour une installation |
| « SSH non confirmé » | ne rien faire pendant 2 minutes : l'ancienne configuration revient. Relancer ensuite |
| « l'image de l'outil ne se construit pas » | Docker Desktop est-il démarré ? |
| « Decryption failed » | mauvais mot de passe des secrets |
| Un script `make …@install` échoue | son message est dans l'erreur. Le relancer à la main sur le serveur montre tout, puis relancer `ansible@apply` |

## Développement

Le dossier `ansible/` :

| Fichier | Rôle |
|---|---|
| `site.yml` | l'ordre des étapes |
| `tasks/` | une étape par fichier |
| `group_vars/all.yml`, `host_vars/` | réglages communs, puis par serveur |
| `plugins/callback/bilan.py` | le bilan de fin, en français |
| `Dockerfile`, `requirements.txt` | l'outil et ses versions, suivies par Dependabot |

Les scripts `make …@install` restent la référence : Ansible prépare le système, dépose les réglages
et les secrets là où ils les attendent, puis les lance. Aucune collection à installer : seulement les
modules fournis avec Ansible.

À chaque pull request qui touche ces fichiers, GitHub Actions installe pour de vrai une machine
Ubuntu 26.04 jetable (`make ansible@smoke`) : installation, second passage sans changement,
vérification qui ne modifie rien, retour automatique de SSH, limite des journaux de Docker, secrets
absents des journaux. La connexion depuis Windows à de vrais serveurs a été essayée à la main, avec
`ansible@check` : elle marche.
**Non essayés**, car il faudrait de vrais services : le certificat Let's Encrypt et l'API OVH, l'envoi
d'un e-mail, Healthchecks.io (remplacé par un faux), le rôle `agent` de la surveillance, le
redémarrage du serveur, et la mise à jour de Docker (`docker_upgrade`).
