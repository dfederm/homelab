#!/bin/bash
# Programs fan curves into a Nuvoton Super I/O chip (nct6775 driver): each
# channel's temperature source, curve points, and automatic curve mode. The chip
# then runs the curves itself, so fans stay controlled even if nothing on the
# host is running, and the BIOS fan settings can stay at their defaults.
#
# Usage: apply-fan-curves.sh <hwmon-name> <channel>=<source>@<temp>:<duty%>,... [...]
#   e.g. apply-fan-curves.sh nct6798 1=SYSTIN@34:30,38:55,45:80,50:100,55:100
#
# <source> is a temperature label from `sensors` for this chip, with spaces
# written as underscores (e.g. SMBUSMASTER_0). Each curve needs one point per
# pwmN_auto_point* pair the chip exposes. The chip interpolates between points
# and holds the first duty below the first temperature. The last point is the
# critical temperature, where the fan runs at full speed; the driver forces its
# duty to 100% on chips newer than the nct6775.
# Only values that differ are written, so re-running is a no-op.

set -euo pipefail

HWMON_ROOT="${HWMON_ROOT:-/sys/class/hwmon}"
# nct6775-family pwmN_enable value for the automatic curve mode ("SmartFan IV").
CURVE_MODE=5

die() {
    echo "ERROR: $*" >&2
    exit 1
}

[ $# -ge 2 ] || die "usage: $0 <hwmon-name> <channel>=<source>@<temp>:<duty%>,... [...]"
chip="$1"
shift

dir=""
for name_file in "$HWMON_ROOT"/hwmon*/name; do
    [ -f "$name_file" ] && [ "$(cat "$name_file")" = "$chip" ] || continue
    [ -z "$dir" ] || die "more than one hwmon device is named $chip"
    dir=$(dirname "$name_file")
done
[ -n "$dir" ] || die "no hwmon device named $chip; is its kernel module loaded?"

# pwmN_temp_sel takes the N of the tempN input to follow.
temp_index() {
    local label_file label index=""
    for label_file in "$dir"/temp*_label; do
        [ -f "$label_file" ] || continue
        label=$(cat "$label_file")
        [ "${label// /_}" = "$1" ] || continue
        [ -z "$index" ] || die "more than one $chip temperature is labeled $1"
        index=${label_file##*/temp}
        index=${index%_label}
    done
    [ -n "$index" ] || die "$chip has no temperature labeled $1"
    echo "$index"
}

# Validate every curve before writing anything, so a bad value never leaves a
# channel half-rewritten.
writes=()
seen=" "
for spec in "$@"; do
    [[ "$spec" =~ ^([0-9]+)=([A-Za-z0-9_]+)@([0-9:,]+)$ ]] \
        || die "bad curve '$spec'; expected <channel>=<source>@<temp>:<duty%>,..."
    ch="${BASH_REMATCH[1]}"
    source_label="${BASH_REMATCH[2]}"
    [[ "$seen" != *" $ch "* ]] || die "pwm$ch has more than one curve"
    seen+="$ch "
    IFS=, read -ra points <<< "${BASH_REMATCH[3]}"

    [ -f "$dir/pwm${ch}_enable" ] || die "$chip has no pwm$ch"
    temp_sel=$(temp_index "$source_label")
    writes+=("pwm${ch}_temp_sel $temp_sel")

    point_files=("$dir"/pwm"${ch}"_auto_point*_pwm)
    [ "${#points[@]}" -eq "${#point_files[@]}" ] \
        || die "pwm$ch needs ${#point_files[@]} points, got ${#points[@]}"

    prev_temp=0
    prev_duty=0
    n=0
    for point in "${points[@]}"; do
        [[ "$point" =~ ^([0-9]+):([0-9]+)$ ]] || die "bad point '$point' for pwm$ch; expected <temp>:<duty%>"
        temp=$((10#${BASH_REMATCH[1]}))
        duty=$((10#${BASH_REMATCH[2]}))
        [ "$duty" -le 100 ] || die "pwm$ch duty ${duty}% is over 100"
        [ "$temp" -le 100 ] || die "pwm$ch temperature ${temp}°C is over 100"
        [ "$temp" -ge "$prev_temp" ] && [ "$duty" -ge "$prev_duty" ] \
            || die "pwm$ch points must not decrease in temperature or duty"
        prev_temp=$temp
        prev_duty=$duty
        n=$((n + 1))
        writes+=("pwm${ch}_auto_point${n}_temp $((temp * 1000))")
        writes+=("pwm${ch}_auto_point${n}_pwm $(((duty * 255 + 50) / 100))")
    done
    [ "$prev_duty" -eq 100 ] || die "pwm$ch last point must be 100% (the chip's critical full-speed point)"
    # The driver only enters curve mode once the points are consistent, so the
    # mode is written after them.
    writes+=("pwm${ch}_enable $CURVE_MODE")
done

changed=0
for entry in "${writes[@]}"; do
    read -r file value <<< "$entry"
    [ "$(cat "$dir/$file")" = "$value" ] && continue
    echo "$value" > "$dir/$file"
    actual=$(cat "$dir/$file")
    [ "$actual" = "$value" ] || die "$file reads $actual after writing $value"
    changed=$((changed + 1))
done

if [ "$changed" -gt 0 ]; then
    echo "  $chip fan curves updated ($changed value(s) written)"
else
    echo "  $chip fan curves already match"
fi
