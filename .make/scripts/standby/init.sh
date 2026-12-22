#!/usr/bin/env bash
# Prepares the copies of this server's prod instances to a standby server:
# HOST, or STANDBY_HOST of .env. Once per standby server (an instance may
# use another one, in its project's .env), in two passes. Safe to run again.
#
# 1. Generates what the copies need, in secrets/standby/<server>/ (never
#    committed): an SSH key of their own, the password of the repository,
#    and the host key of the standby server. Then prints what to give the
#    standby server (make standby@authorize there) and stops.
# 2. Once authorized: creates the restic repository on the standby server.
#
# @usage make standby@init [HOST=<standby server>]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

host="${HOST:-$STANDBY_HOST}"
[ -n "$host" ] \
  || die "standby@init : serveur de secours inconnu → HOST=<serveur>, ou la ligne STANDBY_HOST=<serveur> dans .env (ex. vps-ovh.david-grosskost.fr)"
dir="$(standby_secrets "$host")"
refuse_self () {
  ! standby_is_self "$host" \
    || die "standby@init : $host est ce serveur lui-même : une copie gardée ici serait perdue avec lui → indiquer un autre serveur"
}
# Before anything is generated.
refuse_self
key="$dir/ssh-key" known_hosts="$dir/known-hosts" password="$dir/password"
[[ $STANDBY_NAME =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "standby@init : STANDBY_NAME invalide : $STANDBY_NAME"
for tool in ssh-keygen ssh-keyscan sftp openssl; do
  command -v "$tool" >/dev/null || die "standby@init : $tool introuvable"
done

( umask 077 && mkdir -p "$dir" )
if [ -f "$key" ]; then
  info "Clé SSH déjà présente ($key)."
else
  ( umask 077 && ssh-keygen -q -t ed25519 -N "" -C "standby $STANDBY_NAME" -f "$key" )
  info "Clé SSH générée ($key)."
fi
if [ -f "$password" ]; then
  info "Mot de passe déjà présent ($password)."
else
  ( umask 077 && openssl rand -base64 32 > "$password" )
  info "Mot de passe généré ($password)."
fi
if [ -s "$known_hosts" ]; then
  info "Empreinte du serveur de secours déjà connue ($known_hosts)."
else
  ssh-keyscan -t ed25519 "$host" 2>/dev/null > "$known_hosts.tmp" || true
  [ -s "$known_hosts.tmp" ] \
    || { rm -f "$known_hosts.tmp"; die "standby@init : $host injoignable en SSH"; }
  mv "$known_hosts.tmp" "$known_hosts"
  info "Empreinte de $host enregistrée : $(ssh-keygen -lf "$known_hosts" | awk '{print $2}')"
fi
# Again, now that its host key is known.
refuse_self

user="standby-$STANDBY_NAME"
# Opens the SFTP session the copy will use, and leaves at once.
if ! sftp -q -b /dev/null -i "$key" \
    -o UserKnownHostsFile="$known_hosts" -o StrictHostKeyChecking=yes -o BatchMode=yes \
    "$user@$host" >/dev/null 2>&1; then
  cat <<MSG

  Pas encore autorisé sur $host. Sur ce serveur de secours, lance :

    cd /srv/server && git pull && make standby@authorize FROM=$STANDBY_NAME

  Il demande deux choses, à copier depuis ce serveur-ci (jamais dans un chat) :
    - la clé publique :  cat $PWD/$key.pub
    - le mot de passe :  cat $PWD/$password
      (gardé là-bas pour la bascule : sans lui, la copie est illisible)

  Puis relance ici : make standby@init$([ -n "${HOST:-}" ] && printf ' HOST=%s' "$host")

MSG
  exit 0
fi
info "Accès SFTP à $host : OK ($user)."

if restic_standby_run "$host" cat config >/dev/null 2>&1; then
  info "Dépôt de secours déjà créé sur $host."
else
  restic_standby_run "$host" init
  info "Dépôt de secours créé sur $host."
fi
info "Ensuite : make standby@run (première copie), make standby@schedule (copies programmées), make standby@alert."
