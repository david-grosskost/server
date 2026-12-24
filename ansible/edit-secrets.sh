#!/usr/bin/env bash
# In the container (make ansible@secrets): opens the secrets of a server in an
# editor, in memory, and writes them back encrypted.
#
# @param string $1 Server
set -euo pipefail
umask 077

file="/secrets/$1.yml" work=/root/secrets.yml password=/root/vault-password

if [ ! -f "$password" ]; then
  read -r -s -p "  Mot de passe qui chiffre les secrets de $1 : " first
  printf '\n'
  [ "${#first}" -ge 12 ] || { printf '  Trop court : 12 caractères au moins. Rien n'"'"'a changé.\n' >&2; exit 1; }
  if [ ! -f "$file" ]; then
    read -r -s -p "  Le même, une seconde fois : " second
    printf '\n'
    [ "$first" = "$second" ] || { printf '  Les deux sont différents. Rien n'"'"'a changé.\n' >&2; exit 1; }
  fi
  printf '%s\n' "$first" > "$password"
fi

if [ -f "$file" ]; then
  cat "$file" > "$work"
  ansible-vault decrypt --vault-password-file "$password" "$work" >/dev/null 2>&1 \
    || { printf '  Mot de passe refusé. Rien n'"'"'a changé.\n' >&2; exit 1; }
else
  cat /ansible/secrets/example.yml > "$work"
fi

while :; do
  # shellcheck disable=SC2086 # a command and its arguments
  $ANSIBLE_EDITOR "$work"
  # The value is never shown: only where the mistake is.
  problem="$(python3 - "$work" <<'PY'
import sys, yaml
try:
    data = yaml.safe_load(open(sys.argv[1], encoding="utf-8"))
    if not isinstance(data, dict):
        print("le fichier doit contenir des lignes « nom: valeur »")
except yaml.YAMLError as error:
    mark = getattr(error, "problem_mark", None)
    print(f"erreur d'écriture vers la ligne {mark.line + 1}" if mark else "fichier illisible")
PY
)"
  [ -n "$problem" ] || break
  printf '  %s.\n' "$problem" >&2
  [ -t 0 ] || exit 1
  read -r -p "  Entrée : corriger. Ctrl+C : abandonner. " _
done

ansible-vault encrypt --vault-password-file "$password" "$work" >/dev/null
cat "$work" > "$file"
# On Linux: to the user of the project, not to root.
chown --reference=/secrets "$file" 2>/dev/null || true
printf '  Secrets de %s enregistrés, chiffrés (ansible/secrets/%s.yml).\n' "$1" "$1"
printf '  Garde le mot de passe ET une copie de ce fichier dans ton gestionnaire de mots de passe.\n'
