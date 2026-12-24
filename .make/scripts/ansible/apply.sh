#!/usr/bin/env bash
# Installs a server: system, SSH, firewall, Docker, reverse proxy, this
# repository, monitoring. What is already there is kept: safe to run again.
# Asks for the name of the server, typed, before doing anything (CONFIRM=<name>
# answers in advance). See docs/ansible.md.
#
# @usage make ansible@apply SERVER=vps-ovh [ARGS="-e system_upgrade=true"]
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_server ansible@apply
answer="${CONFIRM:-}"
if [ -z "$answer" ]; then
  printf '\n  Installation de %s (%s). Pour voir sans rien changer : make ansible@check SERVER=%s\n\n' \
    "$SERVER" "$(server_address)" "$SERVER"
  read -r -p "  Pour confirmer, tape le nom du serveur : " answer || true
fi
[ "$answer" = "$SERVER" ] || die "ansible@apply : « $answer » n'est pas « $SERVER » : rien n'a été fait"
run_playbook ansible@apply
