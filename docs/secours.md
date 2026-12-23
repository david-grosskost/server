# Copie de secours

Régulièrement (par défaut toutes les heures), chaque serveur copie ses **instances
SuiteCRM de prod** sur un autre serveur, son **serveur de secours**. Si un serveur tombe,
la prod repart sur l'autre à partir de la dernière copie : au plus une heure de saisies
perdue, par défaut. La bascule est **manuelle** : c'est une personne qui la décide, après
une alerte.

Exemple : la prod de Cyclo Simon est sur le VPS Hostinger ; ses copies vont sur le VPS
OVH. Chaque serveur peut être à la fois celui qui envoie et celui qui reçoit.

## Ce qui est copié

Pour chaque instance de prod **en service** du serveur (`compose.prod.yaml` dans son
dossier, conteneurs démarrés) : son
dossier `/srv/suitecrm/<instance>` (fichiers, réglages, secrets de l'instance) et le dump
de sa base, fait juste avant. Comme pour les sauvegardes nocturnes, ni les fichiers bruts
de MariaDB, ni les caches. Les démos et les autres environnements ne sont pas copiés.

Les copies vont dans un dépôt [restic](https://restic.net/) **chiffré**, sur le serveur
de secours, par SFTP, marquées du nom de l'instance. Rétention, par instance : les 4
dernières copies, puis une par heure sur 24 heures, puis une par jour sur 7 jours, soit une
trentaine en tout (voir « Le ménage des vieilles copies »).

## Le ménage des vieilles copies

- **Quand** : une fois par jour, au premier passage à partir de 4 h, que des copies aient été
  faites ou non à ce passage. Serveur éteint à 4 h : au passage suivant. La date du dernier
  ménage réussi est dans `data/standby/<serveur de secours>.pruned`.
- **Où** : sur chaque serveur de secours utilisé par les prods de ce serveur. Celui d'un
  réglage refusé (invalide, ce serveur lui-même, pas préparé) est ignoré.
- **En échec** : signalé à Healthchecks.io, et retenté au passage suivant, une fois par
  passage. Les copies continuent.
- **Une prod arrêtée, retirée ou en `STANDBY=off` garde ses dernières copies** : la règle
  compte les copies de chaque prod, pas les jours écoulés. Pour les supprimer :
  `make standby@forget`.
- **Un seul passage à la fois** : pendant un long ménage, les passages programmés ne font
  rien, et une commande lancée à la main attend son tour. Aucune copie n'est donc faite
  pendant ce temps. Au-delà d'une heure, Healthchecks.io peut écrire que la copie est en
  retard : attendre la fin du ménage.
- **Interrompu** (serveur redémarré…) : le verrou laissé dans le dépôt est retiré seul au bout
  de 30 minutes ; d'ici là, les passages échouent et le disent.

`make standby@prune-preview` montre ce que le ménage garderait et supprimerait, sans rien
effacer. `make standby@run STANDBY_MAINTENANCE=1` le fait tout de suite.

## Réglages : le serveur, puis chaque client

Les réglages du serveur (`/srv/server/.env`) valent pour toutes ses prods. La fréquence
d'un client, ou l'absence de copie, se choisit dans le **Suite Manager** : fiche du client,
onglet « Sauvegardes », « Réglage de la copie de secours ». Elle agit au déploiement suivant
de sa prod.

Du plus fort au plus faible :

1. **Le Suite Manager** : la variable `STANDBY_SETTING` de l'environnement GitHub
   `production` du dépôt client. Le déploiement (devkit v0.48.0 ou plus récent) l'ajoute à la
   fin du `.env` de l'instance. Absente ou `default` (« Réglage du serveur »), elle ne change
   rien.
2. **Le `.env` du dépôt client** (`suitecrm-client-<client>`), à côté de `APP_SLUG`, recopié
   dans `/srv/suitecrm/<instance>/` à chaque déploiement. C'est là que se change
   `STANDBY_HOST` pour un seul client. Jamais dans `.env.local`, qui garde les secrets de
   l'instance.
3. **Le serveur** : `/srv/server/.env`.

Ne pas modifier le `.env` de l'instance sur le serveur : le déploiement suivant l'écrase.

| Réglage | Défaut | Rôle |
|---|---|---|
| `STANDBY_HOST` | vide (pas de copie) | le serveur de secours (ex. `vps-ovh.david-grosskost.fr`) |
| `STANDBY_EVERY` | `60` | minutes entre deux copies : un multiple de 15 (`15`, `30`, `60`, `120`…) |
| `STANDBY` | `on` | `off` : pas de copie de cette prod |

La copie passe tous les quarts d'heure et ne copie que les prods dont c'est le tour. Un
réglage invalide (ex. `STANDBY_EVERY=20`) arrête la copie de cette prod seulement, avec
une alerte ; les autres continuent. De même pour un `STANDBY_HOST` qui désigne **le
serveur lui-même** (par son nom, son adresse ou sa clé SSH) : la copie serait perdue avec
lui, elle est refusée. `make standby@check` vérifie tous ces réglages sans rien copier. Un client avec un autre serveur de secours que celui
du serveur demande un `make standby@init HOST=<serveur>` de plus (voir « Mise en place »).

Exemple : Cyclo Simon, prod sur le VPS Hostinger, copiée vers le VPS OVH toutes les
heures (réglages du serveur) ; pour un client qui saisit beaucoup, choisir « Tous les
quarts d'heure » dans le Suite Manager.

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

## La clé OVH de la bascule

La bascule fait pointer l'adresse du client vers le serveur de secours, par l'API d'OVH.
Elle utilise une clé **à part**, limitée à l'annuaire (DNS) de `david-grosskost.fr`, rangée
sur chaque serveur qui peut servir de secours (`secrets/ovh-dns`, lisible par l'utilisateur
seul) : la bascule tourne sur le serveur qui marche.

1. Créer la clé (connecté à l'espace client OVH) avec le formulaire
   [eu.api.ovh.com/createToken](https://eu.api.ovh.com/createToken/) : nom
   `bascule-<serveur>`, validité **Unlimited**, et trois droits, en ajoutant les lignes
   avec le bouton **+** :

   | Méthode | Chemin |
   |---|---|
   | GET | `/domain/zone/david-grosskost.fr/*` |
   | POST | `/domain/zone/david-grosskost.fr/*` |
   | PUT | `/domain/zone/david-grosskost.fr/*` |

   Pas de lien pré-rempli : OVH n'en garde que le premier droit (vu le 2 décembre 2026).
   Les clés existantes se voient, et se suppriment, dans l'espace client :
   **Identité, Sécurité & Opérations › Clés API**.
2. Sur le serveur : `make dns@credentials`, puis coller les trois parties (Application
   Key, Application Secret, Consumer Key). Rien ne s'affiche ; la clé est vérifiée
   auprès d'OVH.

`make dns@point NAME=<adresse> [IP=<adresse IP>]` fait pointer une adresse vers ce
serveur (ou `IP`), avec une durée de vie d'une minute : la bascule s'en sert, et on peut
s'en servir pour raccourcir d'avance la durée de vie de l'adresse d'une prod.

## Basculer

Quand le serveur d'une prod est en panne, et qu'on a décidé de basculer, sur le serveur
de secours :

```bash
cd /srv/server && make standby@failover FROM=vps-hostinger INSTANCE=cyclo-simon
```

Elle montre la copie utilisée (la dernière ; `SNAPSHOT=<id>` pour une plus ancienne, voir
`make standby@snapshots` sur le serveur qui envoie, ou les copies reçues), demande de
taper le nom de l'instance, puis :

1. remet en place le dossier de l'instance et sa base, depuis la copie ;
2. démarre SuiteCRM (image déjà là grâce au téléchargement de chaque nuit, sinon
   téléchargée) et attend qu'il soit prêt ;
3. vérifie qu'il répond sur ce serveur, **puis seulement** fait pointer l'adresse ici.

Compter 3 minutes environ (33 secondes à l'essai du 2 décembre 2026, image déjà là), plus
une minute pour que les visiteurs suivent. Ce qui a été saisi après la dernière copie est
perdu (au plus `STANDBY_EVERY` minutes).

Après la bascule :

- **Ne rien déployer** sur cette prod avant son retour : GitHub la déploie toujours sur le
  serveur d'origine (`DEPLOY_HOST` de l'environnement `production` de son dépôt), où il
  redémarrerait l'ancienne instance.
- **Les utilisateurs se reconnectent** : les sessions ne font pas partie de la copie.
- **Un navigateur peut garder l'ancienne adresse** quelques minutes et afficher
  « 404 page not found » (le serveur d'origine, sans l'instance) : Chrome l'a gardée,
  Firefox non. Redémarrer le navigateur, ou attendre.
- **Durée de vie de l'adresse** : elle ne compte que si elle a été raccourcie **avant** la
  panne (`make dns@point` une fois, à la mise en place) ; sinon, les caches peuvent garder
  l'ancienne adresse jusqu'à une heure.

**Quand le serveur en panne repart**, son ancienne instance redémarre avec lui. Elle ne
reçoit plus de visiteurs, mais ses tâches planifiées tourneraient (e-mails compris). Sur
ce serveur, **avant tout** :

```bash
cd /srv/server && make instance@stop INSTANCE=cyclo-simon
```

Une instance arrêtée n'est plus copiée (elle n'est pas en service).

## Revenir sur le serveur d'origine

Une fois le serveur d'origine réparé, l'instance revient avec la même commande, dans
l'autre sens. Il faut que le serveur de secours copie à son tour vers le serveur
d'origine (« Mise en place » dans l'autre sens, une fois pour toutes).

1. Sur le serveur d'origine : `make instance@stop INSTANCE=<instance>` (si pas déjà fait).
2. Sur le serveur de secours, au moment choisi (quelques minutes de coupure) : une copie
   fraîche, puis l'arrêt :
   `make standby@run INSTANCE=<instance> && make instance@stop INSTANCE=<instance>`.
3. Sur le serveur d'origine :
   `make standby@failover FROM=<serveur de secours> INSTANCE=<instance>`. L'ancien
   dossier de l'instance y est mis de côté (`<instance>.before-failover-<date>`).
4. Vérifier, puis supprimer les dossiers mis de côté et l'instance arrêtée du serveur de
   secours.
5. Sur le serveur de secours, supprimer les copies qu'il a faites de l'instance pendant
   qu'elle y tournait (elles ne servent plus) :
   `make standby@forget INSTANCE=<instance>`, qui les liste et demande de taper son nom.

## Juste après un déménagement

Une prod qui vient d'arriver sur un serveur (« Déménager ») n'y a pas encore de copie de
secours. Sans attendre le prochain passage, sur son **nouveau** serveur :

```bash
cd /srv/server && make standby@check && make standby@run INSTANCE=cyclo-simon
```

Seule cette instance est copiée, tout de suite. La commande échoue si elle ne peut pas
l'être (arrêtée, `STANDBY=off`, réglage invalide). Healthchecks.io n'est pas prévenu : ce
passage ne dit rien des autres prods. Si la copie programmée est en cours, la commande
attend sa fin.

## L'image téléchargée d'avance

Chaque nuit vers 5 h, un serveur de secours lit dans la dernière copie de chaque prod
qu'il reçoit son image et sa version, et la télécharge (`make standby@prepare`) : le jour
d'une bascule, elle est déjà là. `make standby@schedule` le programme sur un serveur qui
reçoit des copies (et la copie tous les quarts d'heure sur un serveur qui en envoie).

## Commandes

| Commande | Où | Rôle |
|---|---|---|
| `make standby@init [HOST=<serveur>]` | serveur qui envoie | clé, mot de passe, empreinte, puis dépôt de copies, pour `STANDBY_HOST` ou `HOST` |
| `make standby@authorize FROM=<serveur>` | serveur de secours | autorise un serveur qui envoie, garde son mot de passe |
| `make standby@run` | serveur qui envoie | les copies dont c'est le tour ; `STANDBY_FORCE=1` : toutes, maintenant ; `STANDBY_MAINTENANCE=1` : le ménage aussi, maintenant ; `INSTANCE=<instance>` : celle-là seulement, maintenant |
| `make standby@check` | serveur qui envoie | vérifie les réglages de chaque prod, et que le serveur de secours n'est pas ce serveur ; ne copie rien |
| `make standby@schedule` | chaque serveur | copie tous les quarts d'heure (s'il envoie), image chaque nuit (s'il reçoit) |
| `make standby@snapshots [HOST=<serveur>]` | serveur qui envoie | les copies présentes sur chaque serveur de secours, et leur taille |
| `make standby@prune-preview` | serveur qui envoie | montre ce que le ménage garderait et supprimerait, sans rien effacer |
| `make standby@forget INSTANCE=<instance> [HOST=<serveur>]` | serveur qui envoie | supprime les copies d'une instance qui ne tourne plus ici (après un retour de bascule, un client parti) |
| `make standby@logs` | serveur qui envoie | journal des copies, prochaine copie |
| `make standby@alert` | serveur qui envoie | alerte Healthchecks.io de la copie |
| `make standby@prepare` | serveur de secours | télécharge l'image de chaque prod reçue (chaque nuit) |
| `make standby@failover FROM=<serveur> INSTANCE=<instance> [SNAPSHOT=<id>]` | serveur de secours | bascule : l'instance repart ici, son adresse suit |
| `make instance@stop INSTANCE=<instance>` | serveur revenu, ou de secours au retour | arrête une instance, sans rien supprimer |
| `make instance@forget INSTANCE=<instance>` | chaque serveur où elle a tourné | client parti : ses sauvegardes, son dump et ses copies de secours oubliés ([sauvegardes](sauvegardes.md#oublier-une-instance)) |
| `make standby@smoke` | développement | essai complet du ménage, à part, avec de faux serveurs |
| `make dns@credentials` | chaque serveur de secours | range la clé OVH de la bascule |
| `make dns@point NAME=<adresse> [IP=…]` | où l'on veut | fait pointer une adresse vers ce serveur (durée de vie 1 min) |

Avec la [surveillance](surveillance.md#les-sauvegardes), les copies de chaque prod sont aussi
visibles dans le Suite Manager.

## Vérifier que tout va bien

```bash
make standby@check       # réglages valides, serveur de secours différent et préparé ?
make standby@logs        # la dernière copie a-t-elle réussi ? quand est la prochaine ?
                         # et sur healthchecks.io : le contrôle srv-standby-… est-il vert ?
make standby@snapshots   # une copie par heure (ou selon STANDBY_EVERY) pour chaque prod ?
                         # une trentaine par prod, pas des centaines ?
```
