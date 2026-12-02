# Copie de secours

Régulièrement (par défaut toutes les heures), chaque serveur copie ses **instances
SuiteCRM de prod** sur un autre serveur, son **serveur de secours**. Si un serveur tombe,
la prod repart sur l'autre à partir de la dernière copie : au plus une heure de saisies
perdue, par défaut. La bascule est **manuelle** : c'est une personne qui la décide, après
une alerte.

Exemple : la prod de Cyclo Simon est sur le VPS Hostinger ; ses copies vont sur le VPS
OVH. Chaque serveur peut être à la fois celui qui envoie et celui qui reçoit.

## Ce qui est copié

Pour chaque instance de prod du serveur (`compose.prod.yaml` dans son dossier) : son
dossier `/srv/suitecrm/<instance>` (fichiers, réglages, secrets de l'instance) et le dump
de sa base, fait juste avant. Comme pour les sauvegardes nocturnes, ni les fichiers bruts
de MariaDB, ni les caches. Les démos et les autres environnements ne sont pas copiés.

Les copies vont dans un dépôt [restic](https://restic.net/) **chiffré**, sur le serveur
de secours, par SFTP, marquées du nom de l'instance. Rétention, par instance : les 4
dernières copies, puis une par heure sur 24 heures, puis une par jour sur 7 jours (le
ménage se fait au premier passage après 4 h).

## Réglages : le serveur, puis chaque client

Les réglages du serveur (`/srv/server/.env`) valent pour toutes ses prods. Chaque client
peut les changer dans le `.env` de **son dépôt** (`suitecrm-client-<client>`), à côté de
`APP_SLUG` : relus en pull request, ils arrivent sur le serveur au déploiement suivant
(le `.env` est recopié dans `/srv/suitecrm/<instance>/`). Jamais dans `.env.local`, qui
garde les secrets de l'instance.

| Réglage | Défaut | Rôle |
|---|---|---|
| `STANDBY_HOST` | vide (pas de copie) | le serveur de secours (ex. `vps-ovh.david-grosskost.fr`) |
| `STANDBY_EVERY` | `60` | minutes entre deux copies : un multiple de 15 (`15`, `30`, `60`, `120`…) |
| `STANDBY` | `on` | `off` : pas de copie de cette prod |

La copie passe tous les quarts d'heure et ne copie que les prods dont c'est le tour. Un
réglage invalide (ex. `STANDBY_EVERY=20`) arrête la copie de cette prod seulement, avec
une alerte ; les autres continuent. Un client avec un autre serveur de secours que celui
du serveur demande un `make standby@init HOST=<serveur>` de plus (voir « Mise en place »).

Exemple : Cyclo Simon, prod sur le VPS Hostinger, copiée vers le VPS OVH toutes les
heures (réglages du serveur) ; un client qui saisit beaucoup aurait `STANDBY_EVERY=15`
dans le `.env` de son dépôt.

## Ce qui est en place sur chaque serveur

| | Serveur qui envoie | Serveur de secours |
|---|---|---|
| Réglage | `STANDBY_HOST` dans `.env` | — |
| Clé SSH | `secrets/standby/<serveur de secours>/ssh-key`, propre à cette copie | autorisée pour l'utilisateur `standby-<serveur>`, **SFTP seulement** (ni shell, ni redirection) |
| Copies | — | `/srv/backups/standby/<serveur>/restic`, seul endroit où cet utilisateur peut écrire ; hors de la sauvegarde nocturne (déjà chiffrées) |
| Mot de passe des copies | `secrets/standby/<serveur de secours>/password` | `secrets/standby-from-<serveur>-password`, pour la bascule |
| Programmation | `srv-standby.timer`, tous les quarts d'heure | — |
| Alerte | contrôle Healthchecks.io `srv-standby-<serveur>` | — |

Le dossier `.ssh` de l'utilisateur `standby-<serveur>` appartient à root : la clé ne peut
pas se modifier elle-même.

## Mise en place

Une fois par serveur qui envoie et par serveur de secours (ex. Hostinger vers OVH ;
pour un client qui va ailleurs, refaire 1 à 3 avec `HOST=<son serveur de secours>`) :

1. **Sur le serveur qui envoie** : ajouter `STANDBY_HOST=<serveur de secours>` dans
   `/srv/server/.env` (ex. `STANDBY_HOST=vps-ovh.david-grosskost.fr`), puis
   `make standby@init`. Il génère la clé et le mot de passe, note l'empreinte du serveur
   de secours, et affiche la commande suivante.
2. **Sur le serveur de secours** : `make standby@authorize FROM=<serveur qui envoie>`
   (ex. `FROM=vps-hostinger`). Il demande la clé publique et le mot de passe, à copier
   depuis le serveur qui envoie avec les deux `cat` affichés à l'étape 1. Le mot de passe
   ne s'affiche pas ; il ne passe jamais par un chat ni un dépôt.
3. **Sur le serveur qui envoie** : `make standby@init` à nouveau (crée le dépôt de
   copies), puis `make standby@run` (première copie) et `make standby@schedule`
   (passage tous les quarts d'heure).
4. **Alerte** : sur healthchecks.io, un contrôle `srv-standby-<serveur>` :
   **Period 1 hour**, **Grace 1 hour**. Puis `make standby@alert` sur le serveur qui
   envoie, et coller son adresse de signal.

## Commandes

| Commande | Où | Rôle |
|---|---|---|
| `make standby@init [HOST=<serveur>]` | serveur qui envoie | clé, mot de passe, empreinte, puis dépôt de copies, pour `STANDBY_HOST` ou `HOST` |
| `make standby@authorize FROM=<serveur>` | serveur de secours | autorise un serveur qui envoie, garde son mot de passe |
| `make standby@run` | serveur qui envoie | les copies dont c'est le tour ; `STANDBY_FORCE=1` : toutes, maintenant |
| `make standby@schedule` | serveur qui envoie | un passage tous les quarts d'heure |
| `make standby@snapshots [HOST=<serveur>]` | serveur qui envoie | les copies présentes sur chaque serveur de secours, et leur taille |
| `make standby@logs` | serveur qui envoie | journal des copies, prochaine copie |
| `make standby@alert` | serveur qui envoie | alerte Healthchecks.io de la copie |

## Vérifier que tout va bien

```bash
make standby@logs        # la dernière copie a-t-elle réussi ? quand est la prochaine ?
                         # et sur healthchecks.io : le contrôle srv-standby-… est-il vert ?
make standby@snapshots   # une copie par heure (ou selon STANDBY_EVERY) pour chaque prod ?
```
