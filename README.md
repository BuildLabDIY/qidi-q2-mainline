# QIDI Q2 → mainline Klipper (Raspberry Pi + Happy Hare)

An installer that moves a stock QIDI Q2 to clean mainline Klipper with a Raspberry Pi host:
it flashes all three boards (MAIN, THR toolhead, filament box), builds `printer.cfg`, and sets up Happy Hare
for the QIDI box, KAMP, KlipperScreen, Spoolman and a calibration menu. One run, about 20 minutes.

The whole move took about half a year (June–December 2026), most of it spent waiting for PR reviews and merges.
Not everything is merged yet: some Klipper changes are still applied as a patch from `install/offline/`.
These PRs went upstream along the way:

**Klipper** (Klipper3d/klipper)

| PR | What it does | Status |
|---|---|---|
| [#7384](https://github.com/Klipper3d/klipper/pull/7384) | CS1237: fix for the 27th clock pulse when reading the toolhead load cell ADC | ✅ merged 30.09 |
| [#7394](https://github.com/Klipper3d/klipper/pull/7394) | CS1237: the first sample after a start is discarded (it was unreliable) | ✅ merged 21.10 |
| [#7390](https://github.com/Klipper3d/klipper/pull/7390) | USB support for the MAIN board on GD32F425 (not STM32) | ⏳ open, waiting for review; shipped here as `offline/q2_usb_only.patch` |
| [#7391](https://github.com/Klipper3d/klipper/pull/7391) | load cell "on demand": read only while probing, plus `TRACK_FORCE` | ⏳ open, waiting for [#7417](https://github.com/Klipper3d/klipper/pull/7417) to be merged |

Related PR by another author: [#7417](https://github.com/Klipper3d/klipper/pull/7417) (per-session load cell data collector). We tested it on the Q2, and a crash on an empty data batch was fixed after our report.

**Happy Hare** (moggieuk/Happy-Hare)

| PR | What it does | Status |
|---|---|---|
| [#1119](https://github.com/moggieuk/Happy-Hare/pull/1119) | type-B: gate operations without a gate sensor (first PR for the QIDI box) | closed automatically 30.08 when v4 was released |
| [#1198](https://github.com/moggieuk/Happy-Hare/pull/1198) | drying temperature: a general v4 bug, the temperature never rose above the minimum | ✅ merged |
| [#1199](https://github.com/moggieuk/Happy-Hare/pull/1199) | `qidi_box` profile: software I2C on PA8/PC9 instead of a bus that does not exist | ✅ merged |
| [#1200](https://github.com/moggieuk/Happy-Hare/pull/1200) | `qidi_box` profile: default heater name `<unit>_heater` | ✅ merged |
| [#1201](https://github.com/moggieuk/Happy-Hare/pull/1201) | `cut_tip`: the move away from the cutter uses the same condition as the move in | ✅ merged |
| [#1202](https://github.com/moggieuk/Happy-Hare/pull/1202) | `qidi_box` profile: preload to the hub sensor instead of a blind move, `homing_max` 1500 | ✅ merged |
| [#1228](https://github.com/moggieuk/Happy-Hare/pull/1228) | `cut_tip`: removed the move away after the cut | ❌ closed by the author 22.09 |
| [#1229](https://github.com/moggieuk/Happy-Hare/pull/1229) | spool rotation: profile attribute `gear_rotates_spool` instead of comparing vendors | ✅ merged 20.09 |
| [#1230](https://github.com/moggieuk/Happy-Hare/pull/1230) | `qidi_box` profile: built-in NFC readers (2 × FM1780 on SPI2) | ✅ merged 20.09 |
| [#1317](https://github.com/moggieuk/Happy-Hare/pull/1317) | atomic replacement of processed G-code (no truncated files left behind) | ✅ merged 03.10 |
| [#1327](https://github.com/moggieuk/Happy-Hare/pull/1327) | drying while printing: `heater_rotate_in_print`, limit based on the drying data of loaded gates | ✅ merged 22.10 |
| [#1468](https://github.com/moggieuk/Happy-Hare/pull/1468) | `heater_pause_temp`: dryer temperature while paused (unchanged by default) | ✅ merged 27.10 |
| [#1511](https://github.com/moggieuk/Happy-Hare/pull/1511) | `endless_spool_auto_groups`: EndlessSpool groups built from the gate map (material + color) | ✅ merged 09.11 |
| [#1627](https://github.com/moggieuk/Happy-Hare/pull/1627) | box encoder on PC3 (`PIN_ENCODER`) for a hub with a buffer | ✅ merged 01.12 |

Statuses as of early December 2026.

**What it was tested on.** Full installs from scratch (20.08 and 25.09.2026) were run on a QIDI Q2 with **stock QIDI firmware 1.1.1**:
on 20.08 all three boards were reverted to stock before the run, on 25.09 both cases were tested, with and without the box. Both times the install went through in a single run.

## Wiring

![Schematic](hardware/Schematic_QIDI-Q2.png)

![PCB 2 - Isolated toolhead UART](hardware/QIDI-Q2-UART-PCB.png)

Two separate boards: **PCB 1** — power and wiring (24 V → DC-DC → 5 V for the Pi and the display), **PCB 2** — galvanically isolated UART to the toolhead.
PDF: [hardware/Schematic_QIDI-Q2.pdf](hardware/Schematic_QIDI-Q2.pdf), EasyEDA sources: [hardware/easyeda/](hardware/easyeda/).
Step-by-step guide: [docs/INSTRUCTION.md](docs/INSTRUCTION.md).

## Electronics enclosure

| CAD render | Installed on the printer |
| --- | --- |
| [![Assembled enclosure CAD render](hardware/electronics-enclosure/Q2-Enclosure-Assembled.png)](hardware/electronics-enclosure/) | [![Assembled enclosure installed on the printer](hardware/electronics-enclosure/photos/enclosure-assembled.jpg)](hardware/electronics-enclosure/photos/enclosure-assembled.jpg) |

The enclosure separates the heat-generating electronics from the main heated print chamber. A dedicated fan cools the stepper drivers and the Raspberry Pi CPU. Small openings route cables out of the enclosure. The base mounts using the original MAIN board screws.

Print the enclosure parts in ABS or ASA.

[Electronics enclosure guide](hardware/electronics-enclosure/README.md)

## Display

I'm sharing the display parts as-is in STEP format so you can edit the models to fit your own setup.

[Display STEP files](hardware/display/)

| Display installed on the printer | Side view of the mount |
| --- | --- |
| [![Front view of the display installed on the QIDI Q2](hardware/display/display-front.jpg)](hardware/display/display-front.jpg) | [![Side view of the display mount](hardware/display/display-mount-side.jpg)](hardware/display/display-mount-side.jpg) |

## Layout

| Folder | Contents |
|---|---|
| `install/` | the install kit; copy it as a whole to the Raspberry Pi as `~/Q2_mainline_install` |
| `docs/` | short guide: hardware, install, revert, common problems |
| `hardware/` | schematic of both boards (power and UART isolator), EasyEDA sources, datasheets |
| `stock_reference/` | stock QIDI configs for comparison |

## Two scenarios

1. **Whole printer** (with or without the box): `./install-all.sh`
2. **Box only**: the system is already on mainline and a QIDI box with stock firmware was added later:
   `./install-all.sh --only-box`. MAIN, THR, Klipper and configs are left alone.

Flags: `--skip-flash`, `--no-screen`, `--only-config`, `--only-flash`, `--yes`, `--lang=en`, `--reset`.

## Requirements

- QIDI Q2 on stock firmware (MKS bootloaders in place). No ST-Link and no toolhead disassembly needed.
- Raspberry Pi 3B+/4 with MainsailOS, SSH working.
- **An isolator on the toolhead UART** (`hardware/`). Without it the toolhead can burn the Pi with 24 V.
- **A USB isolator** if you are connecting a QIDI Box to the Raspberry Pi.
- Kitchen scales with at least a 500 g range for the load cell calibration.

## Install

From the PC (on Windows `scp` loses the executable bit, so `chmod` is required):

```
scp -r install klipper@<IP>:~/Q2_mainline_install
ssh klipper@<IP> "chmod +x ~/Q2_mainline_install/*.sh ~/Q2_mainline_install/*.py ~/Q2_mainline_install/qidi_uart_tools/*"
```

On the Pi: `cd ~/Q2_mainline_install && ./install-all.sh`. The script asks for the language, the sudo password
and a confirmation. The calibration menu opens at the end.

The final check should show `klipper`, `moonraker`, `KlipperScreen`: active,
and MMU `enabled=True gates=4` (if the box is present). `crowsnest: failed` without a camera is normal.

## Good to know

- **MAIN is a GD32F425, not an STM32.** DFU ID `28e9:0189`. The GD32 USB patch is required
  (`install/offline/q2_usb_only.patch`): selecting `MACH_STM32F407` does not replace it.
- 🚨 **Never use `--dfuse-address …:force:mass-erase`.** It erases the MKS bootloader (first 32 KB),
  and after that only BOOT0 brings the board back. The normal command is `dfu-util -a 0 -s 0x08008000:leave`.
- After a failed flash the THR toolhead is revived by shorting RST with tweezers in sync with `hid-flash`.
  It usually works on the 5th–10th attempt.
- The toolhead runs over UART at 500000 baud. The CS1237 load cell runs at 640 SPS.
- Versions are pinned in `install/versions.env` (Happy Hare, Klipper). Moonraker holds the same
  pins (`pinned_commit`), so the update button in Mainsail does not move them.
- Spoolman is installed from the release `spoolman.zip`, not from git: git has no built web client.
- Re-running over a failed install (`--reset`) after the Happy Hare step is not guaranteed to work.
  Starting from a clean SD card is safer.

## After install

1. **Load cell calibration**: required, do not print without it (`./calibrate_loadcell.sh`).
2. PID for your own printer: `PID_CALIBRATE HEATER=extruder TARGET=250`, `HEATER=heater_bed TARGET=100`, then `SAVE_CONFIG`.
   Stock QIDI PID values are used by default.
3. EndlessSpool groups: by default every gate is on its own. Gates with the same filament are grouped with
   `MMU_ENDLESS_SPOOL_GROUPS`.
4. Spools in Spoolman and RFID tags: `MMU_GATE_MAP GATE=N SPOOLID=M`.
   Do not run `MMU_SPOOLMAN REFRESH=1` in `push` mode: it wipes the assignment.
5. The box can be switched on and off without reinstalling: Mainsail → Machine → Service Control → `mmu-toggle`.

## Revert to stock

[install/99-revert-to-stock.md](install/99-revert-to-stock.md): `./99-revert-to-stock.sh all` returns all three boards to
the stock QIDI firmware.

## License and third-party files

This repository is distributed under the **GNU GPL v3.0** — see [LICENSE](LICENSE). This covers the scripts, configs,
patches, documentation and the schematics in `hardware/`.

Based on: the mainline config sections and patches come from [MisterSheikh/Qidi_Q2_Mainline_Klipper](https://github.com/MisterSheikh/Qidi_Q2_Mainline_Klipper)
(GPL-3.0, a copy with its `LICENSE` is in `install/offline/qidi_q2_patches.tgz`).
The installer sets up Klipper, Happy Hare, KAMP (GPL-3.0), Moonraker, Mainsail, KlipperScreen and Spoolman, each under its own license.

Files that are not ours, included as is and not covered by this repository's GPL:

| Path | Whose | Source |
|---|---|---|
| `install/stock_firmware/` | stock QIDI firmware (MAIN, THR, box) | QIDI, release Q2 V1.1.1 ([QIDITECH/QIDI_Q2](https://github.com/QIDITECH/QIDI_Q2)) |
| `install/qidi_uart_tools/` | QIDI flashing utilities | stock QIDI Q2 system |
| `stock_reference/` | stock QIDI configs | [53Aries/Q2-Firmware](https://github.com/53Aries/Q2-Firmware) |
| `hardware/datasheets/` | manufacturer datasheets | Analog Devices, Microchip, Mornsun, QIDI |

## Support

This project took about half a year of evenings, upstream PRs and waiting for reviews.
It also cost three Raspberry Pi 4 boards: 24 V found its way onto the UART pins
(GPIO14/15) and took the BCM2711 with it each time. The galvanic isolator in
`hardware/` exists because of them. Rest in peace, little ones.

If this saved you a board or a weekend, you can buy the next Pi:

| Coin or token | Network | Address |
|---|---|---|
| TRX and supported TRC-20 tokens | TRON | `TTP9vNXgi6pTXHxUao3fa59eJpmY2LWGMd` |
| BNB and supported BEP-20 tokens | BNB Smart Chain | `0x90E327470754712Ef284A7aF7b165b281B736119` |
| ETH and supported ERC-20 tokens | Ethereum Mainnet | `0xe48cD072Bb0fd445FA3D1c034A494871aB87Ce7E` |
| BTC | Bitcoin Mainnet | `bc1qzr7ruzw4pmpylys2jwt469jvjy6m3ht8plcuar` |

For USDT, USDC, or any other token, use the matching address and network above.
