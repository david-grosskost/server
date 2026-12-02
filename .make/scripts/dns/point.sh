#!/usr/bin/env bash
# Points an address of a prod to a server: its A record, with a short life
# (DNS_TTL, one minute), created if missing. The zone is the last two parts
# of the address (david-grosskost.fr), or DNS_ZONE.
#
# @usage make dns@point NAME=cyclo-simon.david-grosskost.fr [IP=<address>]
#        (IP: this server's by default)
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

name="${NAME:-}"
[[ $name =~ ^[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)+$ ]] \
  || die "dns@point : NAME=<adresse complète> (ex. cyclo-simon.david-grosskost.fr)"
ip="${IP:-$(server_ip)}"
[[ $ip =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "dns@point : adresse IP invalide : « $ip »"
zone="${DNS_ZONE:-$(printf '%s' "$name" | awk -F. '{print $(NF-1)"."$NF}')}"
sub="${name%."$zone"}"
[ "$sub" != "$name" ] && [ -n "$sub" ] || die "dns@point : $name n'est pas dans la zone $zone"

ids="$(ovh_api GET "/domain/zone/$zone/record?fieldType=A&subDomain=$sub" | tr -d '[] ')"
body="{\"target\":\"$ip\",\"ttl\":$DNS_TTL}"
if [ -z "$ids" ]; then
  ovh_api POST "/domain/zone/$zone/record" "{\"fieldType\":\"A\",\"subDomain\":\"$sub\",\"target\":\"$ip\",\"ttl\":$DNS_TTL}" >/dev/null
  info "Entrée A $sub.$zone créée → $ip (durée de vie $DNS_TTL s)."
else
  [[ $ids != *,* ]] || die "dns@point : plusieurs entrées A pour $name ($ids) : à régler à la main chez OVH"
  ovh_api PUT "/domain/zone/$zone/record/$ids" "$body" >/dev/null
  info "Entrée A $sub.$zone → $ip (durée de vie $DNS_TTL s)."
fi
# The zone is published only once refreshed.
ovh_api POST "/domain/zone/$zone/refresh" >/dev/null
info "Zone $zone publiée. Les visiteurs suivent d'ici une minute (ou la durée de vie précédente)."
