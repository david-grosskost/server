# Sauvegardes

Chaque nuit vers 3 h 30, `make backup@run` sauvegarde tout `/srv` dans un dépôt
[restic](https://restic.net/) : chiffré, et dédupliqué (un fichier qui n'a pas changé
n'est pas recopié, une sauvegarde de plus ne coûte presque rien).

## Ce qui est sauvegardé

Tout `/srv`, donc pour chaque projet son code de déploiement, ses fichiers `.env` et
ses secrets, et ses données. Avec ces exceptions :

| Exclu | Pourquoi |
|---|---|
| `/srv/backups` | le dépôt restic lui-même, et les restaurations en cours |
| les instances SuiteCRM d'un environnement non choisi (par défaut : tout sauf `prod`) | une démo se recrée ; voir « Quelles instances » plus bas |
| le contenu de `*/data/db` | les fichiers bruts de MariaDB : copiés pendant que la base tourne, ils peuvent être inutilisables. Les **dumps** les remplacent. |
| le contenu de `*/data/app/cache` et `*/data/app/public/legacy/cache` | caches de SuiteCRM, reconstruits automatiquement |
| le contenu de `/srv/server/data/monitoring` | mesures et journaux de la [surveillance](surveillance.md) : volumineux, sans valeur une fois restaurés (ses réglages et secrets sont sauvegardés) |

Seul le contenu de ces dossiers est exclu : à la restauration, ils existent, vides, avec
leur propriétaire.

Avant chaque sauvegarde, la base de **chaque conteneur MariaDB en marche** est exportée
dans `/srv/server/data/dumps/<conteneur>.sql.gz` (ex. `demo-core-db.sql.gz`), puis
sauvegardée avec le reste. Une nouvelle instance est donc prise en compte toute seule.
Les identifiants sont lus à l'intérieur du conteneur : ils ne sont ni affichés, ni
écrits sur le serveur.

## Quelles instances

Le réglage `BACKUP_ENVIRONMENTS`, dans le fichier `.env` du serveur (`/srv/server/.env`,
créé depuis `.env.example` par `make app@install`, jamais commité), donne les
environnements d'instances SuiteCRM à sauvegarder :

| Valeur | Sauvegardé |
|---|---|
| `prod` (par défaut) | les instances de prod seulement |
| `prod demo` | les prods et les démos |
| `all` | toutes les instances |

Chaque serveur a le sien : il suffit de modifier la ligne dans `.env`, la sauvegarde
suivante en tient compte. Pour une seule sauvegarde, la ligne de commande l'emporte :
`make backup@run BACKUP_ENVIRONMENTS=all`.

L'environnement d'une instance est celui du fichier `compose.<environnement>.yaml` que son
déploiement a copié à côté de `compose.yaml` (`compose.prod.yaml`, `compose.demo.yaml`).
Une instance sans ce fichier, ou avec plusieurs, est sauvegardée quand même. Une instance
laissée de côté l'est entièrement : ni son dossier, ni le dump de sa base. Chaque
sauvegarde affiche les instances gardées et celles laissées de côté.

La règle vaut aussi avant un déploiement : la sauvegarde `pre-deploy` d'une démo ne
contient pas la démo, et `make backup@restore` ne peut pas la restaurer. Les sauvegardes
faites avant ce réglage la contiennent toujours.

## Avant chaque déploiement

Chaque déploiement d'une instance SuiteCRM (workflow `deploy.yml` du devkit) lance d'abord,
sur le serveur :

```bash
make -C /srv/server backup@run BACKUP_TAG=pre-deploy BACKUP_MAINTENANCE=0
```

Une sauvegarde complète, marquée `pre-deploy`, juste avant le changement de version : si la
nouvelle version abîme les données, `make backup@restore INSTANCE=<instance> SNAPSHOT=<id>`
remet l'instance exactement comme avant le déploiement. L'identifiant de la sauvegarde est
affiché dans le résumé du déploiement sur GitHub. Si la sauvegarde échoue, le déploiement
n'a pas lieu.

Le retour arrière automatique (smoke test en échec) ne remet que le code : écraser la base
sans décision humaine ferait perdre ce qui a été saisi entre-temps. La restauration reste
donc un choix, avec cette sauvegarde toute prête.

## Dans le Suite Manager

Sur un serveur où la [surveillance](surveillance.md#les-sauvegardes) est installée, la liste
des sauvegardes et des copies de secours, leur date et leur résultat sont visibles dans le
Suite Manager, en lecture seule. Une restauration se fait toujours ici, sur le serveur.

Serveur où la surveillance est déjà installée, une fois, avec l'utilisateur du serveur
(`ubuntu`) :

```bash
cd /srv/server && git pull --ff-only && make monitoring@update && make monitoring@backups FORCE=1
```

La première lecture cherche les prods de chaque sauvegarde : quelques minutes. Sans
surveillance, rien à faire : les sauvegardes tournent comme avant.

## Rétention

Après chaque sauvegarde nocturne, restic garde, séparément pour les sauvegardes `nightly`
et `pre-deploy` :

- une sauvegarde par jour pendant **7 jours** ;
- une par semaine pendant **4 semaines** ;
- une par mois pendant **12 mois**.

Les autres sont supprimées, puis le dépôt est vérifié (`restic check`).

## Commandes

| Commande | Rôle |
|---|---|
| `make backup@init` | une fois par serveur : génère le mot de passe (`secrets/restic-password`) et crée le dépôt |
| `make backup@run` | sauvegarde maintenant (dumps, sauvegarde, rétention, vérification) ; `BACKUP_TAG=…` change l'étiquette (`nightly` par défaut), `BACKUP_MAINTENANCE=0` saute la rétention et la vérification |
| `make backup@snapshots` | liste les sauvegardes et la taille du dépôt |
| `make backup@schedule` | programme la sauvegarde chaque nuit (timer systemd `srv-backup`, demande `sudo`) |
| `make backup@logs` | journal des dernières sauvegardes et date de la prochaine |
| `make backup@alert` | met en place l'alerte (adresse Healthchecks.io), voir plus bas ; relancer pour la changer, vide pour la retirer |
| `make backup@restore INSTANCE=<instance> [SNAPSHOT=<id>]` | remet une instance SuiteCRM dans l'état d'une sauvegarde (par défaut la dernière), voir plus bas |
| `make instance@forget INSTANCE=<instance>` | oublie une instance arrêtée ou supprimée : ses sauvegardes, son dump, ses copies de secours, voir plus bas |
| `make sudo@install` | une fois par serveur : permet aux workflows GitHub (`deploy`) de lancer `instance@forget`, et rien d'autre (demande `sudo`) |

## Restaurer une instance

```bash
make backup@snapshots                          # choisir la sauvegarde (colonne ID), ou garder la dernière
make backup@restore INSTANCE=demo-core         # la dernière
make backup@restore INSTANCE=demo-core SNAPSHOT=4c1c8d60
```

La commande demande de taper le nom de l'instance pour confirmer, puis `sudo` :

1. elle extrait l'instance et le dump de sa base dans `/srv/backups/restore` : si la
   sauvegarde est incomplète, elle s'arrête sans rien toucher ;
2. elle arrête l'instance et met son dossier de côté
   (`/srv/suitecrm/<instance>.before-restore-<date>`) ;
3. elle met le dossier restauré en place, démarre MariaDB sur une base vide, importe le
   dump, puis démarre le reste et attend qu'il soit en bonne santé.

Elle affiche ensuite comment supprimer l'ancien état une fois l'instance vérifiée, ou
comment y revenir.

La restauration remet aussi la **version** de l'instance au moment de la sauvegarde
(`APP_VERSION` de `.env.local`) : code et base restent cohérents. Le prochain déploiement
la remettra à jour.

## Oublier une instance

Quand un client part (« Retirer le client », `retire.yml` du devkit), ses données ne
doivent plus rester dans les sauvegardes. `make instance@forget INSTANCE=<instance>` :

1. **refuse une instance en marche** (un conteneur de son projet Compose tourne) : on
   n'oublie que les sauvegardes d'une instance arrêtée ou supprimée ;
2. **sauvegardes** : chaque instantané contient tout `/srv`, toutes les instances
   ensemble ; aucun ne peut donc être supprimé pour une seule. `restic rewrite`
   réenregistre chaque instantané qui contient l'instance **sans ses fichiers**
   (`/srv/suitecrm/<instance>`, ses restaurations mises de côté
   `<instance>.before-restore-*`, le dump de sa base), puis oublie l'ancien ; `prune`
   récupère la place. Les autres instances restent dans les instantanés réenregistrés,
   intactes ; les instantanés sans elle ne changent pas. **Les identifiants des
   instantanés réenregistrés changent** (ceux d'un résumé de déploiement ancien ne
   valent plus : `make backup@snapshots` donne les nouveaux) ;
3. supprime le **dump** de sa base resté dans `data/dumps/` ;
4. supprime ses **copies de secours** sur chaque serveur de secours (comme
   `standby@forget`).

Chaque partie se relance sans risque : ce qui est déjà oublié est sauté. Lancée dans un
terminal, la commande demande de taper le nom de l'instance. Le résumé dit ce qui a été
oublié. Si le dossier de l'instance existe encore (arrêtée, `MOVED_TO`), elle prévient :
la prochaine sauvegarde le reprendrait ; le supprimer d'abord (`server.sh retire`).

### Depuis les workflows GitHub : la règle `sudo`

`retire.yml` du devkit lance `instance@forget` par SSH, avec l'utilisateur `deploy`, qui
n'a pas `sudo`. `make sudo@install` (une fois par serveur, avec l'utilisateur du serveur,
ex. `ubuntu`) installe `/etc/sudoers.d/srv-instance-forget` :

```
deploy ALL=(ubuntu) NOPASSWD: /srv/server/.make/scripts/instance/forget.sh
```

- `deploy` peut lancer **ce script seul**, en tant qu'`ubuntu`, sans mot de passe ;
  aucune autre commande ;
- le script prend **un seul argument**, un nom d'instance (minuscules, chiffres,
  tirets) : ni chemin, ni joker, ni option ; il refuse une instance en marche ;
- `sudo` vide l'environnement : `deploy` ne peut pas changer les réglages (`.env` du
  dépôt, lisible par `ubuntu` seul en écriture) ;
- avant d'écrire la règle, la commande vérifie que `deploy` ne peut modifier ni le
  script, ni `lib.sh`, ni `.env`, ni aucun dossier sur le chemin, puis fait vérifier le
  fichier par `visudo`.

```bash
cd /srv/server && git pull --ff-only && make sudo@install
sudo -l -U deploy                    # doit lister forget.sh, et rien d'autre de nouveau
```

Pour la retirer : `sudo rm /etc/sudoers.d/srv-instance-forget`. Sans elle, `retire.yml`
le dit et donne la commande à lancer à la main sur le serveur.

## Le mot de passe

`secrets/restic-password` chiffre toutes les sauvegardes. **Sans lui, elles sont
illisibles**, y compris pour toi. Copie-le dans ton gestionnaire de mots de passe
dès `make backup@init`, et ne le colle jamais dans un chat ni dans un dépôt.

## L'alerte

Une sauvegarde nocturne ratée ne doit pas passer inaperçue. Chaque nuit, `backup@run`
envoie un signal à [Healthchecks.io](https://healthchecks.io) : « début », puis
« succès », ou « échec » avec la fin de son journal. Tu reçois un e-mail (ou une
notification sur ton téléphone) si une sauvegarde échoue, mais aussi **si aucun signal
n'arrive** : serveur éteint, timer cassé, disque plein. Les sauvegardes d'avant
déploiement n'envoient rien : leur succès ne doit pas masquer une nuit ratée.

Mise en place, une fois :

1. Sur healthchecks.io, créer un compte, puis un contrôle `srv-backup` :
   **Period 1 day**, **Grace 1 hour**. Copier son adresse de signal (« Ping URL »).
2. Sur le serveur : `make backup@alert`, coller l'adresse (elle ne s'affiche pas). Elle
   est rangée dans `secrets/healthcheck-backup`, lisible par l'utilisateur seul, jamais
   dans le dépôt. Un signal de test est envoyé : le contrôle passe au vert.

Sans ce fichier, les sauvegardes tournent comme avant, sans alerte. Si Healthchecks.io
est injoignable, la sauvegarde continue (le signal manquant déclenchera l'alerte).

## Limite actuelle

Les sauvegardes sont sur le même disque que le serveur : elles protègent d'une
erreur (fichier supprimé, mise à jour ratée, base abîmée), pas de la perte du
serveur. Les prods ont en plus une [copie régulière sur un autre serveur](secours.md) ;
une copie de tout le serveur ailleurs (stockage objet) est prévue plus tard.

## Vérifier que tout va bien

```bash
make backup@logs        # la dernière sauvegarde a-t-elle réussi ? quand est la prochaine ?
                        # et sur healthchecks.io : le contrôle srv-backup est-il vert ?
make backup@snapshots   # une sauvegarde par nuit ?
df -h /srv              # reste-t-il de la place sur le disque ?
```
