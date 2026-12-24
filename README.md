# server

Ce dépôt fait partie de [la plateforme SuiteCRM](https://github.com/david-grosskost/suite-manager/blob/main/docs/plateforme.md) :
la page à lire en premier.

Administration des serveurs qui hébergent les projets (`/srv`), à part du code des projets
eux-mêmes :

- les **sauvegardes** de `/srv`, chaque nuit, avec [restic](https://restic.net/) ;
- le **pare-feu SMTP** : seules les instances de prod, le Suite Manager et la surveillance
  peuvent envoyer des e-mails vers l'extérieur ;
- le **nettoyage** des images Docker, chaque dimanche ;
- la **copie de secours** des prods vers un autre serveur, et la bascule ;
- la **surveillance** des serveurs et des sites (Grafana), avec ses alertes ;
- l'**installation** d'un serveur neuf en une commande, et la vérification d'un serveur existant.

| Dossier du serveur | Contenu |
|---|---|
| `/srv/reverse-proxy` | Traefik, CrowdSec (dépôt `reverse-proxy`) |
| `/srv/suitecrm/<instance>` | une instance SuiteCRM (démo, prod…), déployée par la CI |
| `/srv/suite-manager` | le Suite Manager, sur un seul serveur (dépôt `suite-manager`) |
| `/srv/server` | ce dépôt : scripts, réglages (`.env`), secrets (`secrets/`), dumps des bases |
| `/srv/backups/restic` | le dépôt restic : les sauvegardes elles-mêmes |
| `/srv/backups/standby/<serveur>/restic` | les copies de secours reçues d'un autre serveur |

## Prérequis

- un serveur Linux avec systemd, Docker (28 ou plus), Git et `make`
- un utilisateur membre du groupe `docker`, avec `sudo`

restic tourne dans Docker, dans une version fixée : rien d'autre à installer.

## Installation

**Un serveur neuf, en entier** (système, SSH, Docker, reverse-proxy, puis ce dépôt), depuis un PC :
`make ansible@apply SERVER=…`. **Vérifier un serveur** sans rien y changer :
`make ansible@check SERVER=…`. Voir [Ansible](docs/ansible.md).

Ce dépôt seul, sur un serveur déjà préparé :

```bash
sudo mkdir -p /srv/server && sudo chown "$USER": /srv/server
git clone https://github.com/<compte>/server.git /srv/server
cd /srv/server
make app@install
```

`make app@install` enchaîne tout, et se relance sans risque (ce qui existe est gardé) :
mot de passe et dépôt restic (`backup@init`), adresse de l'alerte Healthchecks.io
(`backup@alert`, Entrée pour passer), première sauvegarde (`backup@run`), sauvegarde
chaque nuit (`backup@schedule`), pare-feu SMTP (`firewall@install`, `firewall@test`) et
nettoyage des images Docker chaque dimanche (`docker@schedule`). Si un dépôt restic est
déjà là (reconstruction), il demande son mot de passe au lieu d'en générer un.

Il reste à lancer, selon le serveur :

| Commande | Quand |
|---|---|
| `make sudo@install` | le serveur accueille des clients : leur retrait efface aussi leurs sauvegardes ([détail](docs/sauvegardes.md#depuis-les-workflows-github--la-règle-sudo)) |
| `make standby@init`, puis la suite | il accueille des prods ([Copie de secours](docs/secours.md#mise-en-place)) |
| `make monitoring@install` | toujours ([Surveillance](docs/surveillance.md#installation)) |

`make` sans argument liste toutes les commandes disponibles.

## Réglages du serveur

Chaque serveur a ses réglages dans `/srv/server/.env`, créé depuis `.env.example` par
`make app@install` et jamais commité : c'est là qu'on les change.

| Réglage | Défaut | Rôle |
|---|---|---|
| `BACKUP_ENVIRONMENTS` | `prod` | environnements des instances SuiteCRM sauvegardées (`prod`, `prod demo`, `all`), voir [Sauvegardes](docs/sauvegardes.md#quelles-instances) |
| `STANDBY_HOST` | vide | serveur de secours qui reçoit les copies des prods (ex. `vps-ovh.david-grosskost.fr`) ; `STANDBY_EVERY` (minutes, `60` par défaut) et `STANDBY` (`on`, `off`) aussi, chaque client pouvant les changer dans le `.env` de son dépôt : voir [Copie de secours](docs/secours.md) |
| `MONITORING_ROLE` | vide | surveillance : `center` (Grafana, un seul serveur) ou `agent` (les autres) ; les autres réglages `MONITORING_…` sont demandés par `make monitoring@install` : voir [Surveillance](docs/surveillance.md) |

## Documentation

| Page | Contenu |
|---|---|
| [Sauvegardes](docs/sauvegardes.md) | ce qui est sauvegardé (instances choisies par environnement), rétention, commandes, oublier une instance (règle `sudo` des workflows), vérifications |
| [Copie de secours](docs/secours.md) | copie régulière des prods vers un autre serveur, réglages par client, bascule et retour, clé OVH, commandes |
| [Pare-feu SMTP](docs/pare-feu.md) | e-mails sortants réservés à la prod, commandes, vérifications |
| [Images Docker](docs/docker.md) | nettoyage hebdomadaire : ce qui est gardé, commandes |
| [Surveillance](docs/surveillance.md) | Grafana, mesures, journaux et alertes des serveurs et des sites : installation, commandes, dépannage |
| [Ansible](docs/ansible.md) | installer un serveur neuf avec une commande, vérifier un serveur existant, secrets, dépannage |
| [Reconstruire le serveur](docs/reconstruire-le-serveur.md) | la même chose à la main, et ce qu'Ansible ne fait pas : GitHub, DNS, instances |

## Développement

```bash
make git@hooks   # active les hooks Git (messages de commit, scripts, secrets)
```

Les messages de commit suivent [Conventional Commits](https://www.conventionalcommits.org/fr/).
