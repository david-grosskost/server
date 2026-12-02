# Copie de secours

Toutes les heures, chaque serveur copie ses **instances SuiteCRM de prod** sur l'autre
serveur, le **serveur de secours**. Si un serveur tombe, la prod repart sur l'autre à
partir de la dernière copie : au plus une heure de saisies perdue. La bascule est
**manuelle** : c'est une personne qui la décide, après une alerte.

Exemple : la prod de Cyclo Simon est sur le VPS Hostinger ; ses copies vont sur le VPS
OVH. Chaque serveur peut être à la fois celui qui envoie et celui qui reçoit.

## Ce qui est copié

Pour chaque instance de prod du serveur (`compose.prod.yaml` dans son dossier) : son
dossier `/srv/suitecrm/<instance>` (fichiers, réglages, secrets de l'instance) et le dump
de sa base, fait juste avant. Comme pour les sauvegardes nocturnes, ni les fichiers bruts
de MariaDB, ni les caches. Les démos et les autres environnements ne sont pas copiés.

Les copies vont dans un dépôt [restic](https://restic.net/) **chiffré**, sur le serveur
de secours, par SFTP. Rétention : une copie par heure sur 24 heures, puis une par jour
sur 7 jours (le ménage se fait à la copie de 4 h).

## Ce qui est en place sur chaque serveur

| | Serveur qui envoie | Serveur de secours |
|---|---|---|
| Réglage | `STANDBY_HOST` dans `.env` | — |
| Clé SSH | `secrets/standby-ssh-key`, propre à cette copie | autorisée pour l'utilisateur `standby-<serveur>`, **SFTP seulement** (ni shell, ni redirection) |
| Copies | — | `/srv/backups/standby/<serveur>/restic`, seul endroit où cet utilisateur peut écrire ; hors de la sauvegarde nocturne (déjà chiffrées) |
| Mot de passe des copies | `secrets/standby-password` | `secrets/standby-from-<serveur>-password`, pour la bascule |
| Programmation | `srv-standby.timer`, toutes les heures | — |
| Alerte | contrôle Healthchecks.io `srv-standby-<serveur>` | — |

Le dossier `.ssh` de l'utilisateur `standby-<serveur>` appartient à root : la clé ne peut
pas se modifier elle-même.

## Mise en place

Une fois par serveur qui envoie (ex. Hostinger vers OVH) :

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
   (toutes les heures).
4. **Alerte** : sur healthchecks.io, un contrôle `srv-standby-<serveur>` :
   **Period 1 hour**, **Grace 1 hour**. Puis `make standby@alert` sur le serveur qui
   envoie, et coller son adresse de signal.

## Commandes

| Commande | Où | Rôle |
|---|---|---|
| `make standby@init` | serveur qui envoie | clé, mot de passe, empreinte, puis dépôt de copies |
| `make standby@authorize FROM=<serveur>` | serveur de secours | autorise un serveur qui envoie, garde son mot de passe |
| `make standby@run` | serveur qui envoie | une copie maintenant |
| `make standby@schedule` | serveur qui envoie | une copie toutes les heures |
| `make standby@snapshots` | serveur qui envoie | les copies présentes sur le serveur de secours, et leur taille |
| `make standby@logs` | serveur qui envoie | journal des copies, prochaine copie |
| `make standby@alert` | serveur qui envoie | alerte Healthchecks.io de la copie |

## Vérifier que tout va bien

```bash
make standby@logs        # la dernière copie a-t-elle réussi ? quand est la prochaine ?
                         # et sur healthchecks.io : le contrôle srv-standby-… est-il vert ?
make standby@snapshots   # une copie par heure ?
```
