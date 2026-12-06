# asus-bq24725a-battery-limit

**Hardware-level battery charge limiting on Linux for legacy ASUS laptops (such as the 2012 ASUS Zenbook UX32VD) that lack `charge_control_end_threshold` in `asus_wmi`.**

## The Problem

Modern ASUS laptops expose battery charge thresholds via the `asus_wmi` kernel driver (`/sys/class/power_supply/BAT0/charge_control_end_threshold`, backed by WMI method `0x00120057` / ASUS Battery Health Charging).

Older ASUS laptops from ~2011–2015 (such as the **ASUS Zenbook UX32VD**) do **not** implement this WMI interface in their BIOS/EC firmware. As a result, `tlp`, `upower`, and desktop settings cannot limit battery charging — a real problem when repurposing these reliable machines as 24/7 Linux homeservers plugged into AC power permanently, where keeping a Li-Polymer battery at 100% (`~4.35 V/cell`) accelerates degradation and risks swelling.

## How It Works

Inspecting the ASUS UX32VD ACPI DSDT reveals that the Embedded Controller (`EC0`) exposes generic SMBus read/write methods (`\_SB.PCI0.LPCB.EC0.SMBR` and `SMBW`) to its internal battery SMBus, where both the Smart Battery (`BADR = 0x0B`) and the **Texas Instruments BQ24725A** battery charger IC (`CADR = 0x09`) reside.

Using the `acpi_call` kernel module, this tool talks directly to the **TI BQ24725A** charger IC and toggles two well-documented bits in **`ChargeOption()` (Register `0x12`)**:

| Register | Bit | Function | Effect |
| :--- | :--- | :--- | :--- |
| `0x12` (`ChargeOption`) | **Bit 0** (`CHRG_INHIBIT`) | `1` = Inhibit charging | **Stops charging cleanly while the AC adapter continues powering the laptop** (`0 W` battery draw/charge). |
| `0x12` (`ChargeOption`) | **Bit 6** (`LEARN`) | `1` = Enable LEARN mode | Temporarily disconnects ACFET/RBFET so the battery discharges into the system without unplugging the power brick. Automatically cleared by hardware if battery voltage drops to depletion threshold, and cleared cleanly on exit/`Ctrl+C`. |

### Built-in Safety Measures
- **Strict IC verification:** Refuses to write a single byte unless `ManufacturerID (0xFE) == 0x0040` (Texas Instruments) and `DeviceID (0xFF) == 0x000B` (BQ24725A).
- **Read-Modify-Write:** Only touches Bit 0 (`CHRG_INHIBIT`) and Bit 6 (`LEARN`); all other EC-configured bits in `0x12` remain untouched.
- **Volatile hardware registers:** BQ24725A SMBus registers are RAM-only (no flash/EEPROM writes). A reboot or power cycle always resets them cleanly.
- **File locking:** Uses `flock` around `/proc/acpi/call` so `--status`, `--discharge-to`, and the background daemon never collide.
- **Controlled discharge safeguards:** `--discharge-to` installs `SIGINT`/`SIGTERM` handlers and a `finally` block to always restore AC power (`LEARN=0, CHRG_INHIBIT=1`), plus a configurable under-load voltage cutoff (`--min-voltage-mv`).

## Requirements

- Linux with Python 3 (standard library only, **no external Python packages required**)
- `acpi_call` kernel module (`acpi-call-dkms` + matching `linux-headers`)

On Debian / Ubuntu:

```bash
sudo apt install acpi-call-dkms linux-headers-$(uname -r)
sudo modprobe acpi_call
```

*(Note: If Secure Boot is enabled, DKMS modules must be signed or Secure Boot disabled.)*

## Step 1: Safe Read-Only Compatibility Test (`--probe`)

Before installing anything, run the **100% read-only probe** to verify that your laptop's DSDT exposes `EC0.SMBR` and has a TI BQ24725A charger IC:

```bash
sudo python3 ./asus-bq24725a-battery-limit --probe
```

Expected output on a compatible laptop:

```text
Probing \_SB.PCI0.LPCB.EC0.SMBR (read-only)...
  Smart Battery (0x0B) RSOC: 100% [OK]
  Charger (0x09) ManufacturerID (0xFE): 0x0040
  Charger (0x09) DeviceID       (0xFF): 0x000B
  ChargeOption     (0x12): 0x9891
  ChargeCurrent    (0x14): 0x0100 (256 mA)
  MaxChargeVoltage (0x15): 0x2260 (8800 mV)
  InputCurrent     (0x3F): 0x0B00 (2816 mA)

Result: COMPATIBLE (TI BQ24725A detected via EC SMBus)
```

*(If your ASUS DSDT uses a different EC path, e.g. `\_SB.PCI0.SBRG.EC0`, pass `--ec-path '\_SB.PCI0.SBRG.EC0'`.)*

## Step 2: Installation

```bash
sudo bash install.sh
```

This will:
1. Run `--probe` to verify compatibility before making changes.
2. Install `/usr/local/sbin/asus-bq24725a-battery-limit`.
3. Enable `acpi_call` on boot via `/etc/modules-load.d/acpi_call.conf`.
4. Install and start `asus-bq24725a-battery-limit.service` (default hysteresis window: **55%–75%**, polling every 15s).

### Customizing Thresholds

Edit `/etc/systemd/system/asus-bq24725a-battery-limit.service` and adjust `--start` and `--stop`:

```ini
ExecStart=/usr/local/sbin/asus-bq24725a-battery-limit --daemon --start 55 --stop 75 --interval 15
```

Then reload and restart:

```bash
sudo systemctl daemon-reload
sudo systemctl restart asus-bq24725a-battery-limit.service
```

> **Reboot behavior:** If the laptop boots while battery capacity is inside the hysteresis window (e.g., 68% with 55–75% thresholds), the daemon defaults to **charging inhibited** so reboots do not trigger unnecessary top-up cycles. Charging only resumes once capacity falls to `<= --start`.

## Usage

```bash
# Check current battery & BQ24725A register status
sudo asus-bq24725a-battery-limit --status

# View daemon logs
journalctl -u asus-bq24725a-battery-limit -n 30

# One-shot manual control
sudo asus-bq24725a-battery-limit --inhibit   # Stop charging (CHRG_INHIBIT=1)
sudo asus-bq24725a-battery-limit --allow     # Allow charging (CHRG_INHIBIT=0)
```

### Optional: Discharge from 100% Without Unplugging AC (`--discharge-to`)

If your laptop sits at 100% in a hard-to-reach location, you can gently discharge it down to your target level using the BQ24725A's `LEARN` mode:

```bash
sudo asus-bq24725a-battery-limit --discharge-to 70
```

> **Warning:** `LEARN` mode disconnects the AC adapter internally while running (just like unplugging the charger). **Only use `--discharge-to` if your battery is healthy enough to power the laptop under load!**
> - You can abort cleanly at any time with `Ctrl+C` (AC power & `CHRG_INHIBIT=1` are restored immediately).
> - The default `--min-voltage-mv 7200` (7.20 V under load = 3.60 V/cell) is calibrated for **2-cell (2S)** packs like the UX32VD (`7.7 V` nominal). Adjust this value proportionally if your laptop uses a 3S (`~10800`) or 4S (`~14400`) pack.
> - Alternatively, you do not need `--discharge-to` at all: simply leave the daemon running and natural self-discharge will slowly lower the battery over time without ever recharging to 100%.

## Uninstallation

```bash
sudo bash uninstall.sh
```

This stops the service, re-enables normal charging (`CHRG_INHIBIT=0`), and removes the installed files.

## Tested Hardware

| Model | BIOS | OS / Kernel | Status |
| :--- | :--- | :--- | :--- |
| **ASUS Zenbook UX32VD** | `UX32VD.212` (09/2012) | Debian 13 (`6.12.118+deb13-amd64`) | Verified working (daemon, reboot persistence, `CHRG_INHIBIT`, `LEARN`) |

### Potentially Compatible Models (Not Yet Chip-Verified)

These are older ASUS laptop families that are plausible candidates because they were sold in the same 2011–2015 platform generation and are known to use TI or ASUS platform chargers on some revisions. **They are not confirmed to expose the BQ24725A at SMBus address `0x09` or to use the same EC SMBus methods.** Run the read-only `--probe` command before installing or writing any register:

| Model family | Likely generation | Verification needed |
| :--- | :--- | :--- |
| **ASUS Zenbook UX21A / UX31A / UX31E** | 2011–2013 ultrabooks | Confirm EC0 SMBus path and charger IDs `0x0040 / 0x000B` |
| **ASUS Zenbook UX32A / UX32LA / UX32LN / UX32VD** | 2012–2014 ultrabooks | Confirm charger IC and EC0 SMBus path; BIOS/board revisions may differ |
| **ASUS Zenbook UX42 / UX52** | 2011–2013 Zenbook models | Confirm 2S/3S battery configuration and SMBus address |
| **ASUS N-Series N56 / N76** | 2012–2014 multimedia laptops | Confirm EC SMBus implementation; variant motherboards may use a different charger |
| **ASUS G-Series G75 / G75VW / G75VX** | 2012–2014 gaming laptops | Confirm 4S support and EC0 register access |
| **ASUS K-Series K55 / K75** | 2012–2013 mainstream laptops | Confirm charger IC and EC SMBus path; many revisions may differ |
| **ASUS Q-Series Q500 / Q501 / Q550** | 2013–2015 hybrid/notebook models | Confirm SMBus charger controller and compatible EC path |

If `--probe` reports `COMPATIBLE`, please open a PR or issue with the exact model, BIOS version, Linux kernel, and probe output. If it reports `NOT COMPATIBLE`, do not continue to `--daemon`, `--inhibit`, or `--allow`; board revisions and BIOS variants can use a different charger IC or EC implementation.

## Technical Notes

- **ACPI SMBus calls used:**
  - Read Word: `\_SB.PCI0.LPCB.EC0.SMBR 0x09 0x09 <REG>` -> returns `[0x0, 0x2, <16-bit value>]`
  - Write Word: `\_SB.PCI0.LPCB.EC0.SMBW 0x08 0x09 <REG> 0x02 <16-bit value>` -> returns `[0x0]`
- **EC interaction:** On the UX32VD, the Embedded Controller writes `ChargeOption` (`0x12`), `ChargeCurrent` (`0x14`), and `MaxChargeVoltage` (`0x15`) on charge-state transitions (e.g., `Full -> Charging`), but does **not** continuously overwrite `CHRG_INHIBIT` afterward. Polling every 15 seconds catches any EC state transition, reboot, or brief power interruption automatically.

## Disclaimer

This tool directly modifies power-management IC registers via ACPI SMBus. Although it verifies the exact TI BQ24725A chip IDs and only writes volatile RAM bits documented in the official TI datasheet (SLUSAB6), use it at your own risk.

## License

MIT — see [LICENSE](LICENSE).
