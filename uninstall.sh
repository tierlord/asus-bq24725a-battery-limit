#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root: sudo bash $0" >&2
  exit 1
fi

echo "1) Stopping and disabling systemd service..."
systemctl disable --now asus-bq24725a-battery-limit.service 2>/dev/null || true

if [ -x /usr/local/sbin/asus-bq24725a-battery-limit ]; then
  echo "2) Re-enabling normal battery charging (CHRG_INHIBIT=0)..."
  /usr/local/sbin/asus-bq24725a-battery-limit --allow || true
fi

echo "3) Removing installed files..."
rm -f /etc/systemd/system/asus-bq24725a-battery-limit.service
rm -f /usr/local/sbin/asus-bq24725a-battery-limit
systemctl daemon-reload

echo "Done. (/etc/modules-load.d/acpi_call.conf was left intact in case other tools use acpi_call.)"
