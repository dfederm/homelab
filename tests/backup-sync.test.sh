#!/bin/bash

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

sync_script="$REPO_DIR/services/backup/backup.sh"
mkdir -p "$TEST_ROOT/bin"

cat > "$TEST_ROOT/bin/rclone" <<'EOF'
#!/bin/sh
echo "$*" >> "$TEST_ROOT/rclone.log"
exit "${TEST_SYNC_EXIT:-0}"
EOF
cat > "$TEST_ROOT/bin/wget" <<'EOF'
#!/bin/sh
for arg; do last="$arg"; done
echo "$last" >> "$TEST_ROOT/wget.log"
exit "${TEST_WGET_EXIT:-0}"
EOF
chmod +x "$TEST_ROOT/bin/"*

export PATH="$TEST_ROOT/bin:$PATH" TEST_ROOT
export BACKUP_DEST=remote:/backup BACKUP_HEARTBEAT_URL=https://kuma/api/push/token

run_sync() {
    rm -f "$TEST_ROOT/rclone.log" "$TEST_ROOT/wget.log"
    sh "$sync_script" > "$TEST_ROOT/output" 2>&1
}

run_sync
grep -q '^sync /data remote:/backup' "$TEST_ROOT/rclone.log"
[ "$(cat "$TEST_ROOT/wget.log")" = "https://kuma/api/push/token" ]

if TEST_SYNC_EXIT=1 run_sync; then
    echo "Expected a failed sync to fail the run" >&2
    exit 1
fi
[ ! -e "$TEST_ROOT/wget.log" ]

TEST_WGET_EXIT=1 run_sync
grep -Fq "heartbeat request failed" "$TEST_ROOT/output"

unset BACKUP_HEARTBEAT_URL
run_sync
[ ! -e "$TEST_ROOT/wget.log" ]

echo "backup sync tests passed"
