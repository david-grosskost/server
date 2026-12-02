#!/usr/bin/env bash
# On the standby server: lets another server (FROM) drop its hourly copies
# here, and keeps their password for a failover. Asks for its public key
# (make standby@init there prints how to get it) and the password of its
# copies (typed, not shown). Safe to run again: replaces both.
#
# FROM gets a user of its own, standby-<FROM>, whose key only opens SFTP
# (no shell, no forwarding). Its home STANDBY_RECEIVE_DIR/<FROM> (inside
# /srv/backups: left out of the nightly backup) and its .ssh belong to root,
# so it can never change its own key; it writes only in restic/ there.
#
# @usage make standby@authorize FROM=vps-hostinger
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

from="${FROM:-}"
[[ $from =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "standby@authorize : FROM=<nom du serveur qui envoie> (ex. FROM=vps-hostinger)"
[ "$from" != "$STANDBY_NAME" ] || die "standby@authorize : $from est ce serveur-ci : à lancer sur le serveur de secours"
sftp_server=""
for path in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/sftp-server; do
  [ -x "$path" ] && { sftp_server="$path"; break; }
done
[ -n "$sftp_server" ] || die "standby@authorize : sftp-server introuvable (paquet openssh-server)"

cat <<MSG

  Copies de $from vers ce serveur ($STANDBY_NAME).
  1. Colle la clé publique de $from (une ligne « ssh-ed25519 … standby $from »), puis Entrée.

MSG
read -r -p "  Clé : " key
[[ $key =~ ^ssh-ed25519\ [A-Za-z0-9+/=]+(\ .*)?$ ]] || die "standby@authorize : clé invalide (attendu : ssh-ed25519 …)"
printf '\n  2. Colle le mot de passe des copies de %s, puis Entrée. Rien ne s'"'"'affiche.\n\n' "$from"
read -r -s -p "  Mot de passe : " password
printf '\n'
[ "${#password}" -ge 20 ] || die "standby@authorize : mot de passe trop court (celui de $STANDBY_SECRETS_DIR/<serveur de secours>/password sur $from)"

user="standby-$from"
home="$STANDBY_RECEIVE_DIR/$from"
if id "$user" >/dev/null 2>&1; then
  info "Utilisateur $user déjà présent."
else
  # A shell is needed to run the forced command; the key allows nothing else.
  run sudo useradd --system --no-create-home --home-dir "$home" --shell /bin/sh "$user"
fi
run sudo mkdir -p "$home/.ssh" "$home/restic"
run sudo chown root:root "$home"
run sudo chmod 755 "$home"
run sudo chown "$user:$user" "$home/restic"
run sudo chmod 700 "$home/restic"
printf 'restrict,command="%s" %s\n' "$sftp_server" "$key" \
  | sudo tee "$home/.ssh/authorized_keys" >/dev/null
run sudo chown -R root:root "$home/.ssh"
run sudo chmod 755 "$home/.ssh"
run sudo chmod 644 "$home/.ssh/authorized_keys"
info "Clé de $from autorisée : SFTP seulement, écriture dans $home/restic."

file="secrets/standby-from-$from-password"
mkdir -p secrets
( umask 077 && printf '%s\n' "$password" > "$file" )
info "Mot de passe des copies gardé dans $PWD/$file (pour la bascule)."
printf '\n'
info "Ensuite, sur $from : make standby@init"
printf '\n'
