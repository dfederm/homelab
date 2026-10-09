#!/bin/bash

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

check="$REPO_DIR/scripts/storage/zfs-snapshot-check.sh"
mkdir -p "$TEST_ROOT/bin" "$TEST_ROOT/config"

cat > "$TEST_ROOT/bin/sanoid" <<'EOF'
#!/bin/bash
echo "$TEST_SANOID_OUTPUT"
exit "$TEST_SANOID_EXIT"
EOF
cat > "$TEST_ROOT/bin/shoutrrr" <<'EOF'
#!/bin/bash
printf '%s\n' "$@" >> "$TEST_NOTIFICATION_LOG"
EOF
# source_env links /etc/homelab.env and names the env file after the host.
printf '#!/bin/bash\n' > "$TEST_ROOT/bin/ln"
printf '#!/bin/bash\necho testhost\n' > "$TEST_ROOT/bin/hostname"
printf '#!/bin/bash\n' > "$TEST_ROOT/bin/logger"
chmod +x "$TEST_ROOT/bin/"*

printf 'HOMELAB_ALERT_SHOUTRRR_URL=pushover://test\n' > "$TEST_ROOT/config/testhost.env"

export PATH="$TEST_ROOT/bin:$PATH"
export CONFIG_DIR="$TEST_ROOT/config"
export TEST_NOTIFICATION_LOG="$TEST_ROOT/notifications"

if [ -e /etc/homelab.env ]; then
    echo "SKIP: /etc/homelab.env exists, so source_env would read this machine's config"
    exit 0
fi

TEST_SANOID_EXIT=0 TEST_SANOID_OUTPUT="OK: all monitored datasets (tank/a) have fresh snapshots" \
    bash "$check" > /dev/null
[ ! -e "$TEST_NOTIFICATION_LOG" ]

for code in 1 2; do
    rm -f "$TEST_NOTIFICATION_LOG"
    if TEST_SANOID_EXIT=$code TEST_SANOID_OUTPUT="CRIT: tank/a has no daily snapshots at all!" \
        bash "$check" > /dev/null 2>&1; then
        echo "Expected overdue snapshots (sanoid exit $code) to fail the check" >&2
        exit 1
    fi
    grep -Fq "CRIT: tank/a has no daily snapshots at all!" "$TEST_NOTIFICATION_LOG"
done

echo "zfs snapshot check tests passed"
