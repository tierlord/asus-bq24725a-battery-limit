#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root: sudo bash $0" >&2
  exit 1
fi

SRC_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "1) Loading acpi_call and probing hardware (read-only)..."
modprobe acpi_call
python3 "$SRC_DIR/asus-bq24725a-battery-limit" --probe

echo
echo "2) Installing /usr/local/sbin/asus-bq24725a-battery-limit ..."
install -m 0755 "$SRC_DIR/asus-bq24725a-battery-limit" /usr/local/sbin/asus-bq24725a-battery-limit

echo "3) Enabling acpi_call on boot (/etc/modules-load.d/acpi_call.conf)..."
echo "acpi_call" > /etc/modules-load.d/acpi_call.conf

echo "4) Installing and starting systemd service..."
install -m 0644 "$SRC_DIR/asus-bq24725a-battery-limit.service" /etc/systemd/system/asus-bq24725a-battery-limit.service
systemctl daemon-reload
systemctl enable --now asus-bq24725a-battery-limit.service

echo
echo "5) Current status:"
/usr/local/sbin/asus-bq24725a-battery-limit --status
