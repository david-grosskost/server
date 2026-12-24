# Nettoyage des images Docker

Chaque release de SuiteCRM laisse une image d'environ 1,7 Go sur le serveur, et
Dependabot en ajoute (MariaDB, Mailpit…). `make docker@prune` retire chaque dimanche
celles dont personne n'a plus besoin.

## Ce qui est gardé

Pour chaque dépôt d'images (`ghcr.io/…/suitecrm-core`, `mariadb`, `restic/restic`…) :

- les **2 tags les plus récents** (`DOCKER_KEEP`) : la version en service et la
  précédente, pour un retour arrière ;
- **toute image utilisée par un conteneur**, démarré ou arrêté, quel que soit son âge.

Sont retirés : les autres tags, les images sans nom (restes de mises à jour) et le cache
de build (rien n'est construit sur le serveur). Les conteneurs, les volumes et `/srv` ne
sont jamais touchés.

Si un retour arrière vise une version déjà retirée, Docker la retélécharge depuis le
registre au démarrage : le nettoyage ne l'empêche pas, il le rallonge d'une minute.

## Les images d'un client retiré

**Toutes** les images d'un client (`…/suitecrm-client-<nom>`), même les 2 dernières, sont
retirées quand il n'a plus rien sur ce serveur. La règle habituelle reste dès qu'un de ces cas
est vrai :

| Cas | Ce qui est regardé |
|---|---|
| Il a un dossier ici, même arrêté | `/srv/suitecrm/<nom>`, `staging-<nom>`, un dossier mis de côté (`<nom>.before-…`), ou tout dossier dont le `.env` cite son image (`APP_IMAGE`) |
| Un conteneur se sert d'une de ses images | démarré ou non |
| Ce serveur garde ses copies de secours | les copies reçues des autres serveurs ([copie de secours](secours.md)) |
| Dans le doute | dossier, réglages ou copies illisibles, dépôt verrouillé, réponse inattendue |

Le journal donne la raison pour chaque client (« règle habituelle (copies de secours de
vps-hostinger) ») et pour chaque image retirée. Les copies ne sont lues que si elles décident :
un client sans dossier ni conteneur ici.

Un client parti dont les copies de secours sont encore là garde donc ses images. Supprimer
ces copies avec `make standby@forget` ou `make instance@forget`, sur le serveur qui les envoyait.

## Commandes

| Commande | Rôle |
|---|---|
| `make docker@prune DRY_RUN=1` | liste ce qui serait gardé et retiré, avec la raison, sans rien retirer |
| `make docker@prune` | nettoie maintenant |
| `make docker@schedule` | une fois par serveur : nettoyage chaque dimanche vers 4 h 30, après la sauvegarde (demande `sudo`) ; relançable sans risque |
| `make docker@logs` | journal des derniers nettoyages et prochain passage |
| `make docker@smoke` | développement : essai à part, sans Docker (fausses images, faux dossiers) |
