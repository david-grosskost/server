#!/usr/bin/env bash
# Writes what the agent cannot find by itself, in data/monitoring/state/,
# every minute (systemd timer of make monitoring@install):
#
# - sites.json: the addresses to test: the prod SuiteCRM instances of this
#   server (instance_environment), and those of MONITORING_SITES (.env). The
#   address of an instance is read in the Traefik labels of its container
#   (.env.local holds secrets, and is not readable). An instance that does not
#   run stays in the list, or its alert would never go out, except:
#   . stopped on purpose (make instance@stop): since its last start;
#   . moved, or taken over by another server: its address leads elsewhere;
#   . deleted (its directory).
# - containers.prom: for each container, its restarts and its kills for lack
#   of memory, and, while it runs, its processor time and memory, read in the
#   kernel's files (cgroup v2), readable by everyone.
# - data.prom, every 15 minutes, on the center: size of the measures and logs.
#
# Each file is written aside, then put in place: never read half-written.
#
# @usage make monitoring@collect
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@collect
umask 022
state="$MONITORING_DATA_DIR/state"
mkdir -p "$state"
CGROUPS="${MONITORING_CGROUPS:-/sys/fs/cgroup}"

# Prints the environment of an instance for the labels: that of its overlay,
# or staging for a staging, which runs with the overlay of a demo.
#
# @param string $1 Instance
label_environment () {
  case $1 in
    staging-*) printf 'staging\n' ;;
    *) instance_environment "$SUITECRM_DIR/$1" ;;
  esac
}

# Whether an address leads to another server. No when it leads nowhere: a
# broken DNS is a failure to report, not a move.
#
# @param string $1 Host name
served_elsewhere () {
  local own address found=0
  own="$(server_ip)"
  [ -n "$own" ] || return 1
  while read -r address _; do
    [ "$address" != "$own" ] || return 1
    found=1
  done < <(getent ahostsv4 "$1" 2>/dev/null || true)
  [ "$found" = 1 ]
}

# Adds a site to the list.
#
# @param string $1 Address, without https://
# @param string $2 Client, may be empty
# @param string $3 Environment, may be empty
add_site () {
  local labels
  labels="\"name\": \"$1\", \"module\": \"site\", \"site\": \"$1\""
  [ -z "$2" ] || labels+=", \"client\": \"$2\""
  [ -z "$3" ] || labels+=", \"environment\": \"$3\""
  sites+=("  {\"targets\": [\"https://$1\"], \"labels\": {$labels}}")
}

# ------------------------------------------------------------------ the sites

sites=() known=()
for dir in "$SUITECRM_DIR"/*/; do
  dir="${dir%/}"
  [ -f "$dir/compose.yaml" ] || continue
  instance="${dir##*/}"
  [[ $instance =~ ^[a-z0-9][a-z0-9-]*$ ]] || continue
  [ "$(label_environment "$instance")" = prod ] || continue

  running=false started="" rule=""
  IFS='|' read -r running started rule < <(docker inspect -f \
    "{{.State.Running}}|{{.State.StartedAt}}|{{index .Config.Labels \"traefik.http.routers.$instance.rule\"}}" \
    "$instance-app" 2>/dev/null || true) || true
  host=""
  if [[ $rule =~ Host\(\`([a-z0-9.-]+)\`\) ]]; then
    host="${BASH_REMATCH[1]}"
  elif [ -f "$state/known-sites" ]; then
    # No container any more: its last known address.
    host="$(awk -v i="$instance" '$1 == i { print $2; exit }' "$state/known-sites")"
  fi
  [ -n "$host" ] || continue
  known+=("$instance $host")

  if [ "$running" != true ]; then
    # Stopped on purpose, and not started since.
    marker="$INSTANCE_STOPPED_DIR/$instance"
    if [ -f "$marker" ] && { [ -z "$started" ] \
        || [ "$(stat -c %Y "$marker")" -ge "$(date -d "$started" +%s)" ]; }; then
      continue
    fi
    ! served_elsewhere "$host" || continue
  fi
  add_site "$host" "$instance" prod
done

read -ra extra <<< "$MONITORING_SITES"
for site in "${extra[@]}"; do
  site="${site#https://}"
  if [[ $site =~ ^[A-Za-z0-9.-]+(:[0-9]+)?(/[A-Za-z0-9._~/-]*)?$ ]]; then
    add_site "$site" "" ""
  else
    info "⚠ MONITORING_SITES : adresse ignorée : « $site »"
  fi
done

{
  printf '[\n'
  for i in "${!sites[@]}"; do
    [ "$i" = 0 ] || printf ',\n'
    printf '%s' "${sites[$i]}"
  done
  printf '\n]\n'
} > "$state/sites.json.tmp"
mv "$state/sites.json.tmp" "$state/sites.json"
[ "${#known[@]}" = 0 ] || printf '%s\n' "${known[@]}" > "$state/known-sites"

# ------------------------------------------------------------- the containers

# Reads a value of a "key value" file of the kernel, or nothing.
#
# @param string $1 File
# @param string $2 Key
kernel_value () {
  local key value
  [ -r "$1" ] || return 0
  while read -r key value; do
    [ "$key" != "$2" ] || { printf '%s\n' "$value"; return 0; }
  done < "$1" 2>/dev/null
  return 0
}

restarts=() kills=() cpu=() memory=() limits=()
mapfile -t ids < <(docker ps -aq --no-trunc)
if [ "${#ids[@]}" != 0 ]; then
  while IFS='|' read -r id name running oom count workdir; do
    labels="container=\"$name\""
    # The same rule as for the logs (monitoring/alloy/common.alloy).
    if [[ $workdir =~ ^/srv/suitecrm/([a-z0-9-]+)$ ]]; then
      instance="${BASH_REMATCH[1]}"
      labels+=",client=\"$instance\""
      environment="$(label_environment "$instance")"
      [ -z "$environment" ] || labels+=",environment=\"$environment\""
    fi
    # Docker keeps the containers in system.slice, or in docker/ without systemd.
    group="$CGROUPS/system.slice/docker-$id.scope"
    [ -d "$group" ] || group="$CGROUPS/docker/$id"

    killed=""
    if [ "$running" = true ]; then
      # Every process killed in the container, even when it goes on.
      killed="$(kernel_value "$group/memory.events" oom_kill)"
      usage="$(kernel_value "$group/cpu.stat" usage_usec)"
      [ -z "$usage" ] || cpu+=("server_container_cpu_seconds_total{$labels} $((usage / 1000000)).$(printf '%06d' $((usage % 1000000)))")
      current="$(cat "$group/memory.current" 2>/dev/null || true)"
      cache="$(kernel_value "$group/memory.stat" inactive_file)"
      # Less the cache the kernel gives back at once, as docker stats does.
      [ -z "$current" ] || memory+=("server_container_memory_bytes{$labels} $((current > ${cache:-0} ? current - ${cache:-0} : 0))")
      limit="$(cat "$group/memory.max" 2>/dev/null || true)"
      [[ ! $limit =~ ^[0-9]+$ ]] || limits+=("server_container_memory_limit_bytes{$labels} $limit")
    fi
    if [ -z "$killed" ]; then
      killed=0
      [ "$oom" != true ] || killed=1
    fi
    kills+=("server_container_oom_kills_total{$labels} $killed")
    restarts+=("server_container_restarts_total{$labels} $count")
  done < <(docker inspect -f \
    '{{.Id}}|{{slice .Name 1}}|{{.State.Running}}|{{.State.OOMKilled}}|{{.RestartCount}}|{{index .Config.Labels "com.docker.compose.project.working_dir"}}' \
    "${ids[@]}" 2>/dev/null || true)
fi

# Prints a measure, in Prometheus' text format.
#
# @param string $1 Name
# @param string $2 Type
# @param string $@ Its lines
measure () {
  [ "$#" -gt 2 ] || return 0
  printf '# TYPE %s %s\n' "$1" "$2"
  shift 2
  printf '%s\n' "$@"
}

{
  measure server_container_restarts_total counter "${restarts[@]}"
  measure server_container_oom_kills_total counter "${kills[@]}"
  measure server_container_cpu_seconds_total counter "${cpu[@]}"
  measure server_container_memory_bytes gauge "${memory[@]}"
  measure server_container_memory_limit_bytes gauge "${limits[@]}"
} > "$state/containers.prom.tmp"
mv "$state/containers.prom.tmp" "$state/containers.prom"

# ------------------------------------------------------------------- the data

if [ "$MONITORING_ROLE" = center ] && [ -z "$(find "$state/data.prom" -mmin -15 2>/dev/null)" ]; then
  {
    printf '# TYPE monitoring_data_bytes gauge\n'
    for store in prometheus loki; do
      # Files come and go while du reads them.
      size="$(du -sk "$MONITORING_DATA_DIR/$store" 2>/dev/null | cut -f1 || true)"
      printf 'monitoring_data_bytes{store="%s"} %s\n' "$store" "$((${size:-0} * 1024))"
    done
  } > "$state/data.prom.tmp"
  mv "$state/data.prom.tmp" "$state/data.prom"
fi

# Run by hand: what it found.
if [ -t 1 ]; then
  info "${#sites[@]} site(s) surveillé(s), ${#restarts[@]} conteneur(s) suivi(s) :"
  grep -o '"site": "[^"]*"' "$state/sites.json" | cut -d'"' -f4 | while read -r site; do info "  https://$site"; done || true
fi
