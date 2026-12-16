#!/bin/bash

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

hook="$REPO_DIR/services/forgejo/post-up.sh"
template="$REPO_DIR/services/forgejo/runner-config.yaml"

CONFIG_DIR="$TEST_ROOT/config"
ENV_FILE="$CONFIG_DIR/host.env"
DOCKER_LOG="$TEST_ROOT/docker.log"
export CONFIG_DIR ENV_FILE DOCKER_LOG
mkdir -p "$CONFIG_DIR" "$TEST_ROOT/bin" "$TEST_ROOT/appdata/forgejo-runner"
printf 'FORGEJO_RUNNER_TOKEN=%s\nDOCKER_APPDATA_ROOT=%s\n' \
    "0123456789abcdef0123456789abcdef01234567" "$TEST_ROOT/appdata" > "$ENV_FILE"

cat > "$TEST_ROOT/bin/docker" <<'EOF'
#!/bin/bash
echo "$*" >> "$DOCKER_LOG"
cat > /dev/null
EOF
chmod +x "$TEST_ROOT/bin/docker"
export PATH="$TEST_ROOT/bin:$PATH"

generated="$TEST_ROOT/appdata/forgejo-runner/config.yml"

# Mirrors the runner's start command: the template, then the appended connections block.
write_generated() {
    cat "$1" > "$generated"
    printf 'server:\n  connections:\n    homelab:\n      url: http://forgejo:3000\n' >> "$generated"
}

expect_restart() {
    : > "$DOCKER_LOG"
    bash "$hook" < /dev/null > "$TEST_ROOT/output" 2>&1
    if [ "$1" = yes ] && ! grep -Fxq 'restart forgejo-runner' "$DOCKER_LOG"; then
        echo "Expected the runner to restart: $2" >&2
        cat "$TEST_ROOT/output" >&2
        exit 1
    fi
    if [ "$1" = no ] && grep -Fq 'restart' "$DOCKER_LOG"; then
        echo "Expected no runner restart: $2" >&2
        cat "$TEST_ROOT/output" >&2
        exit 1
    fi
}

write_generated "$template"
expect_restart no "generated config matches the current template"

sed 's/^log:/logging:/' "$template" > "$TEST_ROOT/old-template.yaml"
write_generated "$TEST_ROOT/old-template.yaml"
expect_restart yes "template changed since the runner started"

{ cat "$template"; printf 'extra: removed\n'; } > "$TEST_ROOT/longer-template.yaml"
write_generated "$TEST_ROOT/longer-template.yaml"
expect_restart yes "trailing template lines were removed"

rm "$generated"
expect_restart yes "generated config is missing"

echo "forgejo runner config tests passed"
