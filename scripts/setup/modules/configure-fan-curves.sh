#!/bin/bash
# Module: configure-fan-curves
#
# Programs fan curves into a Nuvoton Super I/O chip at every boot and every
# setup run, using scripts/apply-fan-curves.sh: each channel's temperature
# source, curve points, and automatic curve mode. The chip then runs the curves
# itself, so the fans stay controlled if host software stops. The BIOS fan
# settings can stay at their defaults; they apply only until the boot unit runs.
#
# Run after configure-sensors, which loads the chip's driver. Emptying
# FAN_CURVES removes the boot unit, and the BIOS curves return at the next reboot.
#
# Env vars:
#   REPO_DIR           (required, set by setup.sh) repo path on this host
#   FAN_CURVES         (optional) space-separated curve prefixes; empty = BIOS curves
#   FAN_CURVE_CHIP     (required with FAN_CURVES) hwmon chip name, e.g. nct6798
#   <PREFIX>_CHANNELS  pwm channel numbers that share the curve, e.g. "1 5 7"
#   <PREFIX>_SOURCE    temperature label from `sensors` the curve follows, e.g. SYSTIN
#   <PREFIX>_POINTS    "<temp °C>:<duty %>" pairs, one per chip curve point

set -euo pipefail

source "$REPO_DIR/scripts/lib.sh"

validate_env REPO_DIR

APPLY_SCRIPT="$REPO_DIR/scripts/apply-fan-curves.sh"
UNIT_NAME="homelab-fan-curves.service"
SYSTEMD_UNIT_DIR="${SYSTEMD_UNIT_DIR:-/etc/systemd/system}"
UNIT_FILE="$SYSTEMD_UNIT_DIR/$UNIT_NAME"

echo "Configuring fan curves..."

if [ -z "${FAN_CURVES:-}" ]; then
    if [ -f "$UNIT_FILE" ]; then
        systemctl disable "$UNIT_NAME" > /dev/null 2>&1 || true
        rm -f "$UNIT_FILE"
        systemctl daemon-reload
        echo "  removed $UNIT_NAME; BIOS fan curves return at next reboot"
    else
        echo "  FAN_CURVES empty; leaving BIOS fan curves"
    fi
    exit 0
fi

validate_env FAN_CURVE_CHIP

curve_args=()
for prefix in $FAN_CURVES; do
    validate_env "${prefix}_CHANNELS" "${prefix}_SOURCE" "${prefix}_POINTS"
    channels_var="${prefix}_CHANNELS"
    source_var="${prefix}_SOURCE"
    points_var="${prefix}_POINTS"
    source_label="${!source_var}"
    read -ra points <<< "${!points_var}"
    points_csv=$(IFS=,; echo "${points[*]}")
    for channel in ${!channels_var}; do
        curve_args+=("$channel=${source_label// /_}@$points_csv")
    done
done

# Applying first validates the curves and reports what changed before the boot
# unit is installed with the same arguments.
bash "$APPLY_SCRIPT" "$FAN_CURVE_CHIP" "${curve_args[@]}"

TEMP_UNIT=$(mktemp)
cat > "$TEMP_UNIT" <<EOF
# Managed by the configure-fan-curves setup module.
[Unit]
Description=Homelab fan curves
After=systemd-modules-load.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/bash $APPLY_SCRIPT $FAN_CURVE_CHIP ${curve_args[*]}

[Install]
WantedBy=multi-user.target
EOF

if [ -f "$UNIT_FILE" ] && cmp -s "$TEMP_UNIT" "$UNIT_FILE"; then
    rm -f "$TEMP_UNIT"
else
    chmod 0644 "$TEMP_UNIT"
    mv "$TEMP_UNIT" "$UNIT_FILE"
    systemctl daemon-reload
    echo "  $UNIT_NAME installed"
fi

systemctl enable --now "$UNIT_NAME" > /dev/null
