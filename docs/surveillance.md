# Surveillance

Savoir en dix secondes si les serveurs et les sites des clients vont bien, et être prévenu
quand ce n'est pas le cas. Tout tourne sur nos serveurs : rien chez Grafana Cloud.

## Comment ça marche

```mermaid
flowchart LR
  subgraph H["VPS Hostinger (agent)"]
    HA[Alloy]
  end
  subgraph O["VPS OVH (centre)"]
    OA[Alloy] --> P[(Prometheus<br>mesures)]
    OA --> L[(Loki<br>journaux)]
    P --> G[Grafana]
    L --> G
  end
  HA -- HTTPS, identifiant --> OA
  G -- e-mail --> D[Toi]
  G -- appel --> S[Suite Manager] -- notification --> D
  O -. signal toutes les 5 min .-> X[Healthchecks.io] -. si plus de signal .-> D
```

- **L'agent** (Grafana Alloy), sur chaque serveur : processeur, mémoire, disque, conteneurs,
  journaux de tous les conteneurs, et un test par minute de chaque site par son adresse
  publique.
- **Le centre**, sur le VPS OVH seulement : Prometheus garde les mesures (30 jours, 5 Go au
  plus), Loki les journaux (14 jours), Grafana les montre et envoie les alertes. Prometheus et
  Loki sont sur un réseau Docker à eux, que ni Internet ni les sites ne joignent.
- **Le témoin extérieur** (Healthchecks.io) : si le VPS OVH tombe, Grafana tombe avec lui.
  Healthchecks.io ne reçoit alors plus de signal, et c'est lui qui écrit.

| Élément | Où |
|---|---|
| Configuration, versions des images | `monitoring/` |
| Réglages du serveur | `.env` (lignes `MONITORING_…`) |
| Mots de passe, identifiants, jeton | `secrets/monitoring/` (sauvegardés) |
| Mesures et journaux | `data/monitoring/` (**pas** sauvegardés : volumineux et sans valeur) |
| Ce qui tourne chaque minute | `srv-monitoring-collect` : liste des sites, état des conteneurs |
| Ce qui tourne à part, chaque minute | `srv-monitoring-backups` : liste des sauvegardes et des copies de secours |
| Ce qui tourne toutes les 5 minutes | `srv-monitoring-witness` : signal au témoin (centre) ; attend, trois minutes au plus, une surveillance qui vient de démarrer |

## La mémoire

Limites de chaque conteneur (`mem_limit`) : **1,9 Go au plus en tout sur le centre, 350 Mo sur
un agent**.

| Conteneur | Limite | `GOMEMLIMIT` |
|---|---|---|
| Grafana | 800 Mo | 640 Mo |
| Prometheus | 400 Mo | 320 Mo |
| Alloy, sur le centre | 350 Mo | 280 Mo |
| Alloy, sur un agent | 250 Mo | 200 Mo |
| Loki | 280 Mo | 240 Mo |
| Porte vers Docker (`socket-proxy`) | 100 Mo | |

- `GOMEMLIMIT` : au-delà, le programme fait le ménage dans sa mémoire plus souvent. Il reste
  sous la limite, car il ne compte ni les fichiers chargés, ni les modules de Grafana.
- Grafana 13 lance un programme par source de données fournie avec lui, utilisée ou non : 15 au
  démarrage. `GF_PLUGINS_DISABLE_PLUGINS` écarte les 13 inutiles ici ; seuls Prometheus et Loki
  restent. À l'essai, 213 Mo au lieu de 547 après le démarrage. Pour ajouter une source de
  données d'un autre type, la retirer de cette liste. Une nouvelle version de Grafana peut en
  apporter d'autres : `make monitoring@smoke` le dit.

## Installation

Dans cet ordre. Tout se relance sans risque : Entrée garde chaque valeur en place.

### À préparer

- **Gmail** : un mot de passe d'application, sur https://myaccount.google.com/apppasswords
  (la validation en deux étapes doit être active).
- **Healthchecks.io** : un nouveau contrôle `srv-monitoring`, période **5 minutes**, délai de
  grâce **10 minutes**. Copier son adresse de signal (« Ping URL »).

### 1. Le centre, sur le VPS OVH

```bash
cd /srv/server && git pull
make monitoring@install     # rôle : center
make monitoring@alert       # colle l'adresse de signal de Healthchecks.io
make monitoring@test        # fausse alerte : l'e-mail doit arriver
```

`monitoring@install` affiche où lire le mot de passe de Grafana (utilisateur `admin`) : le
copier dans le gestionnaire de mots de passe. Grafana :
https://monitoring.david-grosskost.fr

### 2. L'autre serveur, le VPS Hostinger

Sur le **VPS OVH**, créer son identifiant :

```bash
cd /srv/server && make monitoring@agent SERVER=vps-hostinger.david-grosskost.fr
```

Puis sur le **VPS Hostinger** :

```bash
cd /srv/server && git pull
make monitoring@install     # rôle : agent ; colle le mot de passe affiché par la commande cat
```

Les mesures arrivent en une à deux minutes. Vérifier sur le VPS OVH : `make monitoring@status`.

### 3. Le Suite Manager

Sur le **VPS OVH**, `make monitoring@token` crée son jeton et dit quoi mettre dans son `.env`.

## Les deux adresses

| Réglage (`.env`) | Par défaut | Rôle |
|---|---|---|
| `MONITORING_GRAFANA_HOST` | `monitoring.<zone>` | Grafana, dans le navigateur et pour le Suite Manager (`GRAFANA_URL`) |
| `MONITORING_PUSH_HOST` | `monitoring-push.<zone>` | envoi des mesures et des journaux par les autres serveurs |

- **Deux adresses différentes** : la même pour les deux est refusée par `install`, `update` et
  `agent`.
- `make monitoring@install` ne les demande pas et ne les écrit pas. Mais un `.env` créé par
  `make app@install` reprend tout `.env.example`, ces deux lignes comprises, et **une ligne du
  `.env` l'emporte sur la valeur par défaut**.
- Pour en changer : le centre d'abord, puis tout de suite les autres serveurs
  (`make monitoring@update` sur chacun), puis `GRAFANA_URL` dans le `.env` du Suite Manager.
- Entre le centre et un agent, **les envois de cet agent sont perdus** : l'ancienne adresse les
  refuse, et un refus n'est pas réessayé (une panne du centre, si). Au-delà de 5 minutes
  environ, l'alerte « Serveur muet » part.

## Les sites surveillés

La liste se fait seule, chaque minute : toutes les **prods** de `/srv/suitecrm`. L'adresse vient
des étiquettes Traefik du conteneur ; `.env.local` et ses secrets ne sont pas lus.

| Cas | Surveillé ? |
|---|---|
| Nouvelle prod déployée | oui, dans la minute |
| Prod arrêtée par une panne | **oui** : c'est ce qui déclenche l'alerte |
| `make instance@stop` | non, jusqu'à son prochain démarrage |
| Prod déménagée, ou reprise par l'autre serveur (bascule) | non ici : son adresse mène ailleurs |
| Prod retirée (dossier supprimé) | non |
| Démo, staging | pas testés ; leurs conteneurs et leurs journaux sont suivis |

Une prod arrêtée avec `docker compose stop` au lieu de `make instance@stop` alerte : c'est voulu.
Pour d'autres adresses, `MONITORING_SITES` dans le `.env` du serveur (pris en compte seul dans
la minute).

## Les alertes

Un message au début, un rappel par jour, un message quand c'est rétabli. Seuils et textes :
`monitoring/grafana/provisioning/alerting/rules.yaml`.

| Alerte | Quand | Gravité |
|---|---|---|
| Site injoignable | 3 minutes | critique |
| Serveur muet | plus de mesures depuis 5 minutes | critique |
| Disque | plus de 80 %, puis 90 % | attention, puis critique |
| Mémoire | plus de 90 % pendant 10 minutes | attention |
| Processeur | plus de 90 % pendant 15 minutes | attention |
| Conteneur qui redémarre en boucle | 3 redémarrages en 15 minutes | critique en prod, attention ailleurs |
| Conteneur proche de sa limite de mémoire | plus de 90 % de sa limite pendant 10 minutes | attention |
| Conteneur tué faute de mémoire | dès que c'est vu | critique en prod, attention ailleurs |
| Certificat | moins de 14 jours | attention |
| Erreurs dans les journaux d'une prod | plus de 50 en 10 minutes | attention |
| Données de surveillance | plus de 6 Go pour les mesures ou les journaux | attention |

- Un serveur muet ne donne qu'une alerte : ses sites sont testés par lui, ils se taisent avec
  lui. Si un site était déjà en alerte quand son serveur est devenu muet, le message « rétabli »
  de ce site ne veut alors rien dire.
- Loki n'a pas de limite de taille sur un disque : le débit des journaux est limité à l'entrée
  (50 lignes par seconde et par conteneur), et la dernière alerte surveille le reste.
- La mémoire d'un conteneur est comptée comme par `docker stats` : une partie des fichiers
  qu'il relit souvent y figure, alors que le noyau peut la reprendre. Un conteneur sans limite
  n'a pas cette alerte.
- Chaque destinataire est facultatif. Sans e-mail ni Suite Manager, Grafana montre quand même
  les alertes.

## Les sauvegardes

La surveillance publie aussi l'état des [sauvegardes](sauvegardes.md) et des
[copies de secours](secours.md), que le Suite Manager affiche. **Lecture seule** : rien ne lance,
ne restaure ni n'efface une sauvegarde. Aucune alerte Grafana là-dessus : Healthchecks.io reste
seul à prévenir d'une sauvegarde manquée.

- `backup@run` et `standby@run` laissent à la fin une marque dans `data/backup-marks` (date et
  résultat), partagé avec le groupe `docker` : `ubuntu` et `deploy` y écrivent. Une marque
  impossible à écrire est signalée, la sauvegarde continue. Sans surveillance installée : rien.
- `srv-monitoring-backups` relit la liste d'un dépôt après une marque, et au moins toutes les
  12 heures ; après un échec, il attend 15 minutes. Il lit sans verrou (`--no-lock`), dans une
  tâche à part : une copie lente à lire en SFTP ne retarde pas les autres mesures.
- Les prods d'une sauvegarde sont cherchées une seule fois, au premier niveau de
  `/srv/suitecrm`, puis gardées dans `data/monitoring/backups/`. Après `instance@forget`, les
  identifiants changent : elles sont relues.

| Mesure | Étiquettes | Valeur |
|---|---|---|
| `server_backup_timestamp_seconds` | `type`, `snapshot`, `client`, `environment` | date d'une sauvegarde encore présente ; une ligne par prod qu'elle contient, sans `client` si elle n'en contient aucune |
| `server_backup_attempt_timestamp_seconds`, `server_backup_attempt_success` | `type` | dernier passage de ce type ; 1 réussi, 0 en échec |
| `server_backup_read_timestamp_seconds` | | dernière lecture réussie de la liste |
| `server_backup_repository_bytes` | | taille du dépôt (relue une fois par jour) |
| `server_standby_timestamp_seconds` | `kept_on`, `snapshot`, `client`, `environment` | date d'une copie de secours encore présente |
| `server_standby_attempt_timestamp_seconds`, `server_standby_attempt_success` | `client`, `environment` | dernière copie tentée ; 1 réussie, 0 en échec |
| `server_standby_interval_seconds` | `client`, `environment`, `kept_on` | fréquence prévue des copies |
| `server_standby_disabled` | `client`, `environment`, `reason` | 1 : pas de copie |
| `server_standby_read_timestamp_seconds`, `server_standby_repository_bytes` | `kept_on` | comme pour les sauvegardes |

- `server` : le serveur qui a **fait** la sauvegarde ou la copie. `kept_on` : celui qui **garde**
  la copie, tel qu'écrit dans `STANDBY_HOST`. `type` : l'étiquette de la sauvegarde (`nightly`,
  `pre-deploy`…). `snapshot` : l'identifiant court. Seules les **prods** sont listées.
- `reason` : `off` (`STANDBY=off`), `no-host` (pas de `STANDBY_HOST`), `invalid` (réglage
  refusé), `not-prepared` (`make standby@init` à faire), `stopped` (prod arrêtée).
- Ces noms sont lus par le Suite Manager : en changer un casse ses pages.
- **Nombre de séries** : au plus 23 sauvegardes gardées par type, une série par prod contenue ;
  environ 35 copies par prod. Pour un serveur de 5 prods : 200 à 400 séries, très peu pour
  Prometheus.

## Les tableaux de bord

- **Vue d'ensemble** : serveurs, sites, alertes en cours. C'est la page d'accueil.
- **Un serveur** : ses ressources et ses conteneurs.
- **Journaux** : par serveur, par client et par texte.

Ils viennent de `monitoring/grafana/dashboards/` : une modification faite dans Grafana n'est pas
gardée. Pour un essai libre, en faire une copie dans Grafana.

## Commandes

| Commande | Rôle |
|---|---|
| `make monitoring@install` | installe, ou change un réglage (« - » vide une valeur) |
| `make monitoring@agent SERVER=…` | centre : identifiant d'un autre serveur ; `REVOKE=1` le retire |
| `make monitoring@allow` | centre : liste d'autorisation de CrowdSec (voir plus bas) |
| `make monitoring@token` | centre : jeton du Suite Manager, en lecture seule ; `RENEW=1` le remplace |
| `make monitoring@alert` | centre : adresse du témoin extérieur |
| `make monitoring@update` | après un `git pull` : applique la nouvelle version |
| `make monitoring@status` | conteneurs, serveurs, sites, alertes, place prise |
| `make monitoring@logs` | journaux de la surveillance ; `SERVICE=grafana` pour un seul |
| `make monitoring@test` | fausse alerte de bout en bout, depuis n'importe quel serveur |
| `make monitoring@uninstall` | retire tout sauf les données ; `DATA=1` les supprime aussi |
| `make monitoring@backups` | relit les sauvegardes si besoin ; `FORCE=1` : tout, maintenant |
| `make monitoring@collect`, `monitoring@witness` | lancées par les minuteurs ; à la main pour voir |
| `make monitoring@check`, `monitoring@smoke` | développement : contrôles, et essai complet à part |

## Sécurité

- **Envoi des agents** : un identifiant par serveur, demandé par le reverse-proxy, qui ne permet
  que d'écrire. `REVOKE=1` le coupe tout de suite.
- **CrowdSec** : les journaux d'Hostinger citent de vraies attaques, et le pare-feu applicatif
  pourrait bannir ce serveur. `make monitoring@allow` met dans une liste d'autorisation à part
  (`srv-monitoring`) les adresses publiques de nos serveurs, et elles seules. En échange, une
  requête venant de l'un d'eux n'est plus examinée, sur aucun site. Lancée par `install` et
  `agent` ; à relancer si l'adresse d'un serveur change. La liste est dans les données de
  CrowdSec, le dépôt `reverse-proxy` n'est pas modifié.
- **Docker** : l'agent ne voit pas le socket Docker, seulement une porte en lecture seule
  (`socket-proxy`). Il ne voit pas non plus les fichiers du serveur.
- **E-mails** : seul Grafana rejoint le réseau `smtp-out` (voir [Pare-feu SMTP](pare-feu.md)).

## Dépannage

Commencer par `make monitoring@status`, sur le serveur concerné.

| Problème | Que faire |
|---|---|
| Pas d'e-mail | `make monitoring@logs SERVICE=grafana`. « Username and Password not accepted » : refaire le mot de passe d'application, puis `make monitoring@install`. « connection refused » : `make firewall@test` |
| Pas de notification push | l'adresse et le secret de l'appel dans le `.env` du Suite Manager ; `make monitoring@logs SERVICE=grafana` |
| Un serveur est « muet » alors qu'il marche | sur ce serveur : `make monitoring@logs SERVICE=alloy`. `401` : identifiant révoqué ou faux ; `403` : `make monitoring@allow` sur le centre |
| Un site manque | `make monitoring@collect` sur son serveur : il affiche la liste |
| Sauvegardes « inconnues » dans le Suite Manager | sur le serveur : `make monitoring@backups FORCE=1`, qui dit quel dépôt ne se lit pas ; journal : `journalctl -u srv-monitoring-backups` |
| Healthchecks.io écrit alors que Grafana marche | `make monitoring@witness` sur le centre : il dit ce qui ne va pas |
| Mot de passe de Grafana changé puis perdu | `docker exec -it monitoring-grafana grafana cli admin reset-admin-password <nouveau>`, puis l'écrire dans `secrets/monitoring/grafana-admin-password` |
| Trop de journaux | tableau Journaux, « Lignes par conteneur » ; ou baisser `retention_period` dans `monitoring/loki/loki.yml` |

Ne pas changer le mot de passe `admin` dans Grafana sans l'écrire aussi dans
`secrets/monitoring/grafana-admin-password` : les commandes s'en servent.
