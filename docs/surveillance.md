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
| Ce qui tourne toutes les 5 minutes | `srv-monitoring-witness` : signal au témoin (centre) |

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
copier dans le gestionnaire de mots de passe. Grafana : https://grafana.david-grosskost.fr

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
| Conteneur tué faute de mémoire | dès que c'est vu | critique en prod, attention ailleurs |
| Certificat | moins de 14 jours | attention |
| Erreurs dans les journaux d'une prod | plus de 50 en 10 minutes | attention |
| Données de surveillance | plus de 6 Go pour les mesures ou les journaux | attention |

- Un serveur muet ne donne qu'une alerte : ses sites sont testés par lui, ils se taisent avec
  lui. Si un site était déjà en alerte quand son serveur est devenu muet, le message « rétabli »
  de ce site ne veut alors rien dire.
- Loki n'a pas de limite de taille sur un disque : le débit des journaux est limité à l'entrée
  (50 lignes par seconde et par conteneur), et la dernière alerte surveille le reste.
- Chaque destinataire est facultatif. Sans e-mail ni Suite Manager, Grafana montre quand même
  les alertes.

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
| Healthchecks.io écrit alors que Grafana marche | `make monitoring@witness` sur le centre : il dit ce qui ne va pas |
| Mot de passe de Grafana changé puis perdu | `docker exec -it monitoring-grafana grafana cli admin reset-admin-password <nouveau>`, puis l'écrire dans `secrets/monitoring/grafana-admin-password` |
| Trop de journaux | tableau Journaux, « Lignes par conteneur » ; ou baisser `retention_period` dans `monitoring/loki/loki.yml` |

Ne pas changer le mot de passe `admin` dans Grafana sans l'écrire aussi dans
`secrets/monitoring/grafana-admin-password` : les commandes s'en servent.
