#!/usr/bin/env bash
# Checks the configuration of the monitoring with the official tool of each
# program, in its own image (the versions of monitoring/compose*.yaml):
# promtool (configuration, rules and their tests), Loki, Alloy (both roles),
# Docker Compose, and the syntax of the dashboards. Starts nothing, needs no
# setting: run by the CI too. What Grafana makes of its files is only known by
# starting it: make monitoring@smoke.
#
# @usage make monitoring@check
set -euo pipefail
. "$(dirname "$0")/lib.sh"

# Under Git Bash, the paths of the containers are left as they are.
export MSYS_NO_PATHCONV=1
root="$(pwd -W 2>/dev/null || pwd)"

# Prints the image of a program, as pinned in the compose files.
#
# @param string $1 Repository, e.g. grafana/loki
image () { sed -nE "s|^ *image: ($1:.+)$|\1|p" monitoring/compose*.yaml | head -n 1; }

# A throwaway container of an image, with the project's monitoring/ folder.
in_image () { docker run --rm -v "$root/monitoring:/monitoring:ro" "$@"; }

tmp="$(mktemp -d .check.XXXXXX)"
trap 'rm -rf "$tmp"' EXIT
prometheus="$(image prom/prometheus)" loki="$(image grafana/loki)" alloy="$(image grafana/alloy)"

# Each check writes its own log; they run together, and are read in turn.
check_prometheus () {
  in_image --entrypoint promtool -w /monitoring/prometheus "$prometheus" test rules rules.test.yml
  # Without the list of the servers, which make monitoring@install writes.
  in_image --entrypoint sh "$prometheus" -c '
    mkdir -p /tmp/p && sed -e "/generated/d" -e "s|/etc/prometheus/||" /monitoring/prometheus/prometheus.yml > /tmp/p/prometheus.yml \
      && cp /monitoring/prometheus/rules.yml /tmp/p/ && promtool check config --lint=all /tmp/p/prometheus.yml'
}
check_loki () { in_image "$loki" -config.file=/monitoring/loki/loki.yml -verify-config; }
check_alloy () {
  local role
  for role in center agent; do
    mkdir "$tmp/$role"
    cp monitoring/alloy/common.alloy "monitoring/alloy/$role.alloy" "$tmp/$role/"
    docker run --rm -v "$root/$tmp/$role:/etc/alloy:ro" "$alloy" validate /etc/alloy
    # Written as Alloy itself would.
    docker run --rm -v "$root/$tmp/$role:/etc/alloy:ro" "$alloy" fmt --test "/etc/alloy/$role.alloy"
  done
  docker run --rm -v "$root/$tmp/agent:/etc/alloy:ro" "$alloy" fmt --test /etc/alloy/common.alloy
}
check_compose () {
  local role
  for role in center agent; do
    MONITORING_PROJECT=check MONITORING_SERVER=check MONITORING_USER=1000:1000 MONITORING_PUSH_USERS=x \
    MONITORING_DATA=/tmp/data MONITORING_SECRETS=/tmp/secrets MONITORING_SMTP_ENABLED=false \
      docker compose -f monitoring/compose.yaml -f "monitoring/compose.$role.yaml" config --quiet
  done
}
check_dashboards () {
  local file
  for file in monitoring/grafana/dashboards/*.json; do
    ! python3 -c "" 2>/dev/null || python3 -m json.tool "$file" >/dev/null || return 1
    grep -q '"uid": "'"$(basename "$file" .json)"'"' "$file" || { printf '%s : uid différent du nom du fichier\n' "$file"; return 1; }
  done
}

failed=0 pids=()
checks=(prometheus loki alloy compose dashboards)
for name in "${checks[@]}"; do
  ( set -e; "check_$name" ) > "$tmp/$name.log" 2>&1 &
  pids+=($!)
done
for i in "${!checks[@]}"; do
  if wait "${pids[$i]}"; then
    info "✔ ${checks[$i]}"
  else
    info "✘ ${checks[$i]}"
    sed 's/^/      /' "$tmp/${checks[$i]}.log"
    failed=1
  fi
done
[ "$failed" = 0 ] || die "monitoring@check : configuration à corriger"
info "Configuration de la surveillance valide."
