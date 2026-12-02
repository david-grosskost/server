#!/usr/bin/env bash
# Prepares the hourly copy of this server's prod instances to the standby
# server (STANDBY_HOST, in .env), in two passes. Safe to run again.
#
# 1. Generates what the copy needs, in secrets/ (never committed): an SSH key
#    of its own, the password of the repository, and the host key of the
#    standby server. Then prints what to give the standby server
#    (make standby@authorize there) and stops.
# 2. Once authorized: creates the restic repository on the standby server.
#
# @usage make standby@init
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

[ -n "$STANDBY_HOST" ] \
  || die "standby@init : STANDBY_HOST vide → ajouter dans .env la ligne STANDBY_HOST=<serveur de secours> (ex. vps-ovh.david-grosskost.fr)"
[[ $STANDBY_HOST =~ ^[a-z0-9.-]+$ ]] || die "standby@init : STANDBY_HOST invalide : $STANDBY_HOST"
[[ $STANDBY_NAME =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "standby@init : STANDBY_NAME invalide : $STANDBY_NAME"
for tool in ssh-keygen ssh-keyscan sftp openssl; do
  command -v "$tool" >/dev/null || die "standby@init : $tool introuvable"
done

mkdir -p "$(dirname "$STANDBY_KEY_FILE")"
if [ -f "$STANDBY_KEY_FILE" ]; then
  info "Clé SSH déjà présente ($STANDBY_KEY_FILE)."
else
  ( umask 077 && ssh-keygen -q -t ed25519 -N "" -C "standby $STANDBY_NAME" -f "$STANDBY_KEY_FILE" )
  info "Clé SSH générée ($STANDBY_KEY_FILE)."
fi
if [ -f "$STANDBY_PASSWORD_FILE" ]; then
  info "Mot de passe déjà présent ($STANDBY_PASSWORD_FILE)."
else
  ( umask 077 && openssl rand -base64 32 > "$STANDBY_PASSWORD_FILE" )
  info "Mot de passe généré ($STANDBY_PASSWORD_FILE)."
fi
if [ -s "$STANDBY_KNOWN_HOSTS_FILE" ]; then
  info "Empreinte du serveur de secours déjà connue ($STANDBY_KNOWN_HOSTS_FILE)."
else
  ssh-keyscan -t ed25519 "$STANDBY_HOST" 2>/dev/null > "$STANDBY_KNOWN_HOSTS_FILE.tmp" || true
  [ -s "$STANDBY_KNOWN_HOSTS_FILE.tmp" ] \
    || { rm -f "$STANDBY_KNOWN_HOSTS_FILE.tmp"; die "standby@init : $STANDBY_HOST injoignable en SSH"; }
  mv "$STANDBY_KNOWN_HOSTS_FILE.tmp" "$STANDBY_KNOWN_HOSTS_FILE"
  info "Empreinte de $STANDBY_HOST enregistrée : $(ssh-keygen -lf "$STANDBY_KNOWN_HOSTS_FILE" | awk '{print $2}')"
fi

user="standby-$STANDBY_NAME"
# Opens the SFTP session the copy will use, and leaves at once.
if ! sftp -q -b /dev/null -i "$STANDBY_KEY_FILE" \
    -o UserKnownHostsFile="$STANDBY_KNOWN_HOSTS_FILE" -o StrictHostKeyChecking=yes -o BatchMode=yes \
    "$user@$STANDBY_HOST" >/dev/null 2>&1; then
  cat <<MSG

  Pas encore autorisé sur $STANDBY_HOST. Sur ce serveur de secours, lance :

    cd /srv/server && git pull && make standby@authorize FROM=$STANDBY_NAME

  Il demande deux choses, à copier depuis ce serveur-ci (jamais dans un chat) :
    - la clé publique :  cat $PWD/$STANDBY_KEY_FILE.pub
    - le mot de passe :  cat $PWD/$STANDBY_PASSWORD_FILE
      (gardé là-bas pour la bascule : sans lui, la copie est illisible)

  Puis relance ici : make standby@init

MSG
  exit 0
fi
info "Accès SFTP à $STANDBY_HOST : OK ($user)."

if restic_standby_run cat config >/dev/null 2>&1; then
  info "Dépôt de secours déjà créé sur $STANDBY_HOST."
else
  restic_standby_run init
  info "Dépôt de secours créé sur $STANDBY_HOST."
fi
info "Ensuite : make standby@run (première copie), make standby@schedule (toutes les heures), make standby@alert."
