#!/usr/bin/env bash
# Checks the files of ansible/: syntax of the playbook with each inventory,
# and ansible-lint, all at the same time. Reaches no server.
#
# @usage make ansible@lint
set -euo pipefail
. "$(dirname "$0")/lib.sh"

build_image
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp:?}"' EXIT
pids=()

# Starts a check in the background, its output in a file.
#
# @param string $1 Name
# @param string $@ Command, in the container
start () {
  local name="$1"
  shift
  ansible_run -- "$@" > "$tmp/$name" 2>&1 < /dev/null &
  pids+=("$!:$name")
}

start syntaxe ansible-playbook -i inventory/hosts.yml --syntax-check site.yml
start syntaxe-essai ansible-playbook -i tests/inventory.yml --syntax-check site.yml
start ansible-lint ansible-lint --offline

failed=0
for entry in "${pids[@]}"; do
  if wait "${entry%%:*}"; then
    info "✔ ${entry#*:}"
  else
    info "✘ ${entry#*:}"
    cat "$tmp/${entry#*:}"
    failed=1
  fi
done
[ "$failed" = 0 ] || die "ansible@lint : fichiers à corriger"
info "Fichiers Ansible conformes."
