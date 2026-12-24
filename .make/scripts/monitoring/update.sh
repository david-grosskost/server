#!/usr/bin/env bash
# Applies the version of this repository (after a git pull) and the settings
# of .env: checks the configuration, downloads the images, starts the
# containers again, and updates the timers. The data stays. About a minute
# without measures.
#
# @usage make monitoring@update
set -euo pipefail
. "$(dirname "$0")/lib.sh"

require_monitoring monitoring@update
require_distinct_addresses monitoring@update
prepare_monitoring_directories
[ "$MONITORING_ROLE" != center ] || write_generated_files
run monitoring_compose pull --quiet
"$SCRIPTS/monitoring/check.sh"
run monitoring_compose up -d --remove-orphans --force-recreate
"$SCRIPTS/monitoring/schedule.sh"
info "Surveillance à jour. Vérifier, dans une à deux minutes : make monitoring@status"
