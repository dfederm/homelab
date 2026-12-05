#!/bin/bash
# Behavior tests for scripts/apply-fan-curves.sh and the configure-fan-curves
# module, against a fake hwmon tree and a logging systemctl.

set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APPLY="$REPO_DIR/scripts/apply-fan-curves.sh"
MODULE="$REPO_DIR/scripts/setup/modules/configure-fan-curves.sh"
TEST_ROOT=$(mktemp -d)
trap 'rm -rf "$TEST_ROOT"' EXIT

export HWMON_ROOT="$TEST_ROOT/hwmon"
FAKE_BIN="$TEST_ROOT/bin"
export SYSTEMD_UNIT_DIR="$TEST_ROOT/systemd"
export SYSTEMCTL_LOG="$TEST_ROOT/systemctl.log"
mkdir -p "$FAKE_BIN" "$SYSTEMD_UNIT_DIR"

cat > "$FAKE_BIN/systemctl" <<'EOF'
#!/bin/bash
printf '%s\n' "$*" >> "$SYSTEMCTL_LOG"
EOF
chmod +x "$FAKE_BIN/systemctl"
export PATH="$FAKE_BIN:$PATH"

fail() {
    echo "FAIL: $*" >&2
    exit 1
}

# A chip with pwm1..pwm3, five curve points each, as after a BIOS reset: every
# channel follows temp1 and pwm3 is in manual mode.
make_chip() {
    rm -rf "$HWMON_ROOT"
    mkdir -p "$HWMON_ROOT/hwmon0" "$HWMON_ROOT/hwmon1"
    echo k10temp > "$HWMON_ROOT/hwmon0/name"
    echo Tctl > "$HWMON_ROOT/hwmon0/temp1_label"
    local dir="$HWMON_ROOT/hwmon1" ch n
    echo nct6798 > "$dir/name"
    echo SYSTIN > "$dir/temp1_label"
    echo "SMBUSMASTER 0" > "$dir/temp9_label"
    for ch in 1 2 3; do
        echo 5 > "$dir/pwm${ch}_enable"
        echo 1 > "$dir/pwm${ch}_temp_sel"
        for n in 1 2 3 4 5; do
            echo $((40000 + n * 10000)) > "$dir/pwm${ch}_auto_point${n}_temp"
            echo 140 > "$dir/pwm${ch}_auto_point${n}_pwm"
        done
    done
    echo 1 > "$dir/pwm3_enable"
}

point() {
    cat "$HWMON_ROOT/hwmon1/pwm$1_auto_point$2_$3"
}

attr() {
    cat "$HWMON_ROOT/hwmon1/pwm$1_$2"
}

expect_failure() {
    local message="$1"
    shift
    if output=$(bash "$APPLY" "$@" 2>&1); then
        fail "expected failure: $message"
    fi
}

make_chip
CURVE="SYSTIN@34:30,38:55,45:80,50:100,55:100"

output=$(bash "$APPLY" nct6798 "1=$CURVE" "2=SMBUSMASTER_0@34:30,38:55,45:80,50:100,55:100" "3=$CURVE")
[ "$(point 1 1 temp)" = 34000 ] || fail "point temperatures are written in millidegrees"
[ "$(point 1 1 pwm)" = 77 ] || fail "30% duty maps to 77/255"
[ "$(point 2 2 pwm)" = 140 ] || fail "55% duty maps to 140/255"
[ "$(point 2 5 pwm)" = 255 ] || fail "100% duty maps to 255/255"
[ "$(attr 1 temp_sel)" = 1 ] && [ "$(attr 2 temp_sel)" = 9 ] || fail "sources resolve from temperature labels"
[ "$(attr 3 enable)" = 5 ] || fail "a channel outside curve mode is switched into it"
[[ "$output" == *"updated"* ]] || fail "first apply reports an update"

output=$(bash "$APPLY" nct6798 "1=$CURVE" "2=SMBUSMASTER_0@34:30,38:55,45:80,50:100,55:100" "3=$CURVE")
[[ "$output" == *"already match"* ]] || fail "re-applying the same curves is a no-op"

# A bad curve anywhere in the list leaves every channel untouched.
make_chip
expect_failure "unknown source" nct6798 "1=$CURVE" "2=CPUTIN@34:30,38:55,45:80,50:100,55:100"
[ "$(point 1 1 pwm)" = 140 ] || fail "validation runs before any write"
[[ "$output" == *"no temperature labeled CPUTIN"* ]] || fail "source error names the label"

expect_failure "missing source" nct6798 "1=34:30,38:55,45:80,50:100,55:100"
expect_failure "wrong point count" nct6798 "1=SYSTIN@34:30,38:55,45:80,50:100"
expect_failure "decreasing duty" nct6798 "1=SYSTIN@34:30,38:25,45:80,50:100,55:100"
expect_failure "decreasing temperature" nct6798 "1=SYSTIN@34:30,32:55,45:80,50:100,55:100"
expect_failure "duty over 100%" nct6798 "1=SYSTIN@34:30,38:55,45:80,50:100,55:101"
expect_failure "temperature over 100 °C" nct6798 "1=SYSTIN@34:30,38:55,450:80,500:100,550:100"
expect_failure "last point below 100%" nct6798 "1=SYSTIN@34:30,38:55,45:60,50:60,55:60"
expect_failure "duplicate channel" nct6798 "1=$CURVE" "1=$CURVE"
expect_failure "missing chip" nct6779 "1=$CURVE"
expect_failure "missing channel" nct6798 "7=$CURVE"

# Module: prefixes expand to one curve per channel, and the boot unit replays them.
make_chip
run_module() {
    REPO_DIR="$REPO_DIR" FAN_CURVE_CHIP=nct6798 bash "$MODULE"
}
UNIT="$SYSTEMD_UNIT_DIR/homelab-fan-curves.service"

FAN_CURVES="FAN_A FAN_B" FAN_A_CHANNELS="1" FAN_A_SOURCE=SYSTIN FAN_A_POINTS="34:35 38:70 45:85 50:100 55:100" \
    FAN_B_CHANNELS="2" FAN_B_SOURCE="SMBUSMASTER 0" FAN_B_POINTS="50:30 60:45 70:70 80:100 85:100" run_module > /dev/null
[ "$(point 1 1 pwm)" = 89 ] && [ "$(point 2 1 temp)" = 50000 ] && [ "$(attr 2 temp_sel)" = 9 ] \
    || fail "module applies each prefix's source and curve"
grep -qF "apply-fan-curves.sh nct6798 1=SYSTIN@34:35,38:70,45:85,50:100,55:100 2=SMBUSMASTER_0@50:30,60:45,70:70,80:100,85:100" "$UNIT" \
    || fail "boot unit replays the configured curves"
grep -q '^daemon-reload$' "$SYSTEMCTL_LOG" || fail "new unit triggers daemon-reload"

: > "$SYSTEMCTL_LOG"
FAN_CURVES="FAN_A FAN_B" FAN_A_CHANNELS="1" FAN_A_SOURCE=SYSTIN FAN_A_POINTS="34:35 38:70 45:85 50:100 55:100" \
    FAN_B_CHANNELS="2" FAN_B_SOURCE="SMBUSMASTER 0" FAN_B_POINTS="50:30 60:45 70:70 80:100 85:100" run_module > /dev/null
! grep -q '^daemon-reload$' "$SYSTEMCTL_LOG" || fail "unchanged config does not reload systemd"

FAN_CURVES="" run_module > /dev/null
[ ! -e "$UNIT" ] || fail "empty FAN_CURVES removes the boot unit"

echo "fan-curves tests passed"
