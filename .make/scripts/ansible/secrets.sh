#!/usr/bin/env bash
# Creates or changes the secrets of a server: ansible/secrets/<server>.yml,
# encrypted by ansible-vault, never committed. Asks for the password that
# encrypts it, then opens an editor (nano) in the container: the clear text
# only exists in its memory. See docs/ansible.md.
#
# @usage make ansible@secrets SERVER=vps-ovh
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_server ansible@secrets
if [ -z "${ANSIBLE_VAULT_PASSWORD_FILE:-}" ]; then
  [ -t 0 ] || die "ansible@secrets : à lancer dans un terminal"
fi
build_image
ansible_run -v "$(host_path "$ANSIBLE_SECRETS_DIR"):/secrets" \
  -e "ANSIBLE_EDITOR=${ANSIBLE_EDITOR:-nano}" -- edit-secrets "$SERVER"
