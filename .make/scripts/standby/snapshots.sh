#!/usr/bin/env bash
# Lists the copies of this server on the standby server, then their size.
#
# @usage make standby@snapshots
set -euo pipefail
. "$(dirname "$0")/../lib.sh"

restic_standby_run snapshots
restic_standby_run stats --mode raw-data
