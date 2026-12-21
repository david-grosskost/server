#!/usr/bin/env bash
# Lets the deploy user (the GitHub workflows) run make instance@forget, and
# nothing else, as the user of this project: the devkit's retire.yml forgets
# the backups of a client it retired. Once per server; safe to run again
# (asks for sudo).
#
# The rule (/etc/sudoers.d/srv-instance-forget) names the script by its full
# path, with no password: the script itself takes one instance name and
# refuses anything else (a path, a pattern, two arguments) and a running
# instance. Checked before writing: nothing on the way to the script is
# writable by the deploy user (else it could change what sudo runs), and the
# file is checked by visudo before it is put in place.
#
# To remove it: sudo rm /etc/sudoers.d/srv-instance-forget
#
# @usage make sudo@install [DEPLOY_USER=deploy]
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

DEPLOY_USER="${DEPLOY_USER:-deploy}"
RULE_FILE=/etc/sudoers.d/srv-instance-forget
user="$(id -un)"
root="$(pwd)"
script="$root/.make/scripts/instance/forget.sh"

[ "$user" != root ] || die "sudo@install : à lancer avec l'utilisateur du serveur (ex. ubuntu), pas root"
[[ $DEPLOY_USER =~ ^[a-z_][a-z0-9_-]*$ ]] || die "sudo@install : DEPLOY_USER invalide : « $DEPLOY_USER »"
id "$DEPLOY_USER" >/dev/null 2>&1 || die "sudo@install : pas d'utilisateur $DEPLOY_USER sur ce serveur"
[ "$DEPLOY_USER" != "$user" ] || die "sudo@install : $DEPLOY_USER est l'utilisateur du serveur : rien à autoriser"
[ -x "$script" ] || die "sudo@install : $script absent ou non exécutable (git pull ?)"
[ "$(stat -c %U "$script")" = "$user" ] || die "sudo@install : $script n'appartient pas à $user"
command -v visudo >/dev/null || die "sudo@install : visudo introuvable"

# Everything sudo runs or reads on the way: the deploy user must not be able
# to change any of it.
path="$script" checked=()
while :; do
  checked+=("$path")
  [ "$path" = / ] && break
  path="$(dirname "$path")"
done
checked+=("$root/.make/scripts/lib.sh" "$root/.env")
for path in "${checked[@]}"; do
  [ -e "$path" ] || continue
  ! sudo -u "$DEPLOY_USER" test -w "$path" \
    || die "sudo@install : $path est modifiable par $DEPLOY_USER : refusé (il pourrait changer ce que sudo lance)"
done

rule="$(mktemp)"
trap 'rm -f "$rule"' EXIT
cat > "$rule" <<RULE
# Installed by make sudo@install ($root), see docs/sauvegardes.md.
# The GitHub workflows ($DEPLOY_USER) may forget the backups of a retired
# instance, as $user, with this script only (it checks its one argument).
$DEPLOY_USER ALL=($user) NOPASSWD: $script
RULE
visudo -c -q -f "$rule" || die "sudo@install : règle refusée par visudo, rien n'a été installé"
run sudo install -m 440 -o root -g root "$rule" "$RULE_FILE"
sudo visudo -c -q || { run sudo rm -f "$RULE_FILE"; die "sudo@install : sudoers invalide une fois la règle en place : retirée"; }

info "Règle installée ($RULE_FILE) : $DEPLOY_USER peut lancer instance@forget en tant que $user, rien d'autre."
info "Vérifier : sudo -l -U $DEPLOY_USER"
