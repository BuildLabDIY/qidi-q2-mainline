# Changelog

## 31.12.2026 — repository
Base: the clean kit of 06.12. The fixes from 07.12 are applied on top:
- `stock_default/printer.cfg`: universal stock QIDI 1.1.x base config without SAVE_CONFIG; nothing has to be taken from the stock host
  (`install-all.sh`, `build_printer_cfg.py`);
- while building the config, `[include KAMP_Settings.cfg]` → `KAMP/KAMP_Settings.cfg`, `[gcode_macro_break]` is commented out;
- if Klipper does not come up on the intermediate config after Happy Hare, the install no longer stops;
  the check after the final `config_ready` config is still fatal;
- `calibrate_loadcell.sh`: Z is declared again after `G28 X/Y` (fixes "Must home axis first").

Connect the QIDI Box to the Pi through a USB isolator.

## 07.12.2026 — fixes after a tester's run (stock 1.0.0, no box)
The run went through up to and including the load cell calibration. Before sending it to the tester, this version was run on our own Q2.

## 06.12.2026 — clean kit
Backups and personal calibrations removed. HH and Klipper pins collected in `versions.env`, `pinned_commit` in Moonraker,
unit `box0`, outputs `_box0_nfc_rst` and `_beeper` hidden, `CONFIG_OPTION_QIDI_BOX_BUFFER=y`.
Toolhead UART speed is 500000.

## 25.09.2026 — full run on a clean SD card
Both cases, with and without the box, plus `--only-box`. 16 steps, about 22 minutes. Klipper v0.13.0-770.

## 20.08.2026 — first run from scratch
Third SD card, all three boards on stock. Found and fixed a bug in the PYCUT block.
