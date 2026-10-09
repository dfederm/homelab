#!/bin/bash
# zfs-snapshot-check.sh - alert when sanoid's snapshots are overdue.
#
# `sanoid --monitor-snapshots` reports every configured period whose newest
# snapshot is older than sanoid's warn/crit thresholds, including a period that
# has none. Installed as a daily timer by the configure-zfs-snapshots module.

set -euo pipefail

SCRIPT=$(readlink -f "$0")
REPO_DIR=$(dirname "$(dirname "$(dirname "$SCRIPT")")")
export REPO_DIR

source "$REPO_DIR/scripts/lib.sh"
source_env

if status=$(sanoid --monitor-snapshots 2>&1); then
    echo "$status"
    exit 0
fi

echo "$status" >&2
send_alert "homelab storage" \
    "ZFS snapshots on $(hostname) are overdue: $status" "homelab-zfs-snapshots" || true
exit 1
