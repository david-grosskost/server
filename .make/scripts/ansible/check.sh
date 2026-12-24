#!/usr/bin/env bash
# Compares a server with what this repository installs, and lists the
# differences. Changes nothing on it. See docs/ansible.md.
#
# @usage make ansible@check SERVER=vps-ovh
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_server ansible@check
run_playbook ansible@check --check
