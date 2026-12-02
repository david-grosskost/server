#!/usr/bin/env bash
# Saves the OVH API key of the failover (DNS zones only) in
# secrets/ovh-dns (readable by this user only, never in the repository):
# asks for its three parts, typed and not shown, then checks it. Run again
# to change it. How to create the key: docs/secours.md.
#
# @usage make dns@credentials
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

cat <<MSG

  Clé d'API OVH de la bascule (zones DNS seulement), en trois parties.
  Rien ne s'affiche pendant la saisie.

MSG
read -r -s -p "  Application Key : " key; printf '\n'
read -r -s -p "  Application Secret : " secret; printf '\n'
read -r -s -p "  Consumer Key : " consumer; printf '\n'
for value in "$key" "$secret" "$consumer"; do
  [[ $value =~ ^[A-Za-z0-9]{16,64}$ ]] || die "dns@credentials : une des trois parties est vide ou invalide"
done

mkdir -p "$(dirname "$DNS_CREDENTIALS_FILE")"
( umask 077 && printf 'OVH_APPLICATION_KEY=%s\nOVH_APPLICATION_SECRET=%s\nOVH_CONSUMER_KEY=%s\n' \
  "$key" "$secret" "$consumer" > "$DNS_CREDENTIALS_FILE" )
info "Clé enregistrée dans $DNS_CREDENTIALS_FILE."

ovh_api GET "/domain/zone/$DNS_ZONE/record?fieldType=A" >/dev/null \
  || die "dns@credentials : clé refusée par OVH pour la zone $DNS_ZONE (droits GET /domain/zone/$DNS_ZONE/* ?)"
info "Clé acceptée : elle lit les entrées de la zone $DNS_ZONE."
