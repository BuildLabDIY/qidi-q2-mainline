# QIDI Q2 → Raspberry Pi 4 + mainline Klipper

Connect MAIN directly to the Pi over USB. Connect the QIDI Box to the Pi through a USB isolator. Connect the THR toolhead to the Pi UART through a UART isolator. Install kit: [`install/`](../install/).

The move took about half a year, including the wait for PRs, and not all of them are merged yet. The PR list is at the top of the [README](../README.md).

⚠️ **Connect everything only with the power off.** Without isolation, 24 V on the toolhead UART has already burned three Raspberry Pis.

## 1. Hardware

![Schematic](../hardware/Schematic_QIDI-Q2.png)

Schematic: [Schematic_QIDI-Q2.pdf](../hardware/Schematic_QIDI-Q2.pdf). EasyEDA sources (schematic and the isolator PCB): [`hardware/easyeda/`](../hardware/easyeda/).

Two separate boards:

**PCB 1 — power and wiring.** 24 V from the printer PSU → DC-DC 24 → 5 V. The DC-DC powers the Pi (USB-C input) and the display, **take 5 V only from the DC-DC**.
Display data comes from the Pi's USB-A. Toolhead connector: 24 V and GND go to the toolhead, the toolhead UART (WHITE, GREEN, GND) goes to P4.

**PCB 2 — UART isolator.** Sits on the Pi's 40-pin header. ADuM1201 + B0505S + 2 × MIC5205-3.3 (one per side, the grounds of the two sides are kept separate). P3 is the toolhead UART.

Connect P3 and P4 with a piece of USB cable.

| Parts (from the schematic) | Qty |
|---|---:|
| ADUM1201ARZ | 1 |
| MIC5205-3.3YM5 (SOT-23-5) | 2 |
| B0505S-W2R2 | 1 |
| 0805 capacitors: 0.1 µF / 10 µF | 2 each |
| 2×20 pin header, 2.54 mm | 1 |
| XH-2.54-3P | 2 |
| XT30 | 2 |
| DC-DC 24 → 5 V (10–110 V input) | 1 |
| USB-C board for powering the Pi | 1 |

You also need: Raspberry Pi 4, microSD, scales with at least a 500 g range for calibration.

Datasheets and the toolhead board drawing: [`hardware/datasheets/`](../hardware/datasheets/).

## 2. Install

**1.** Write **MainsailOS 64-bit** to the microSD with Raspberry Pi Imager. In the image settings enable SSH and set a user right away.

**2.** Copy the kit from the PC to the Pi. Nothing needs to be taken from the stock host: the config is built from the universal one included in the kit.

```
scp -r install USER@PI_HOST:~/Q2_mainline_install
ssh USER@PI_HOST "chmod +x ~/Q2_mainline_install/*.sh ~/Q2_mainline_install/*.py ~/Q2_mainline_install/qidi_uart_tools/*"
```

`chmod` is required: copying from Windows loses the executable bit.

**3.** On the Pi:

```
cd ~/Q2_mainline_install && ./install-all.sh
```

It asks for the language, the sudo password and `y`. It flashes all three boards by itself. Takes 20–40 minutes: cloning Happy Hare and KlipperScreen takes the longest.
No screen: `--no-screen`. Box added later: `--only-box`.

⚠️ **If the output in the Windows command prompt freezes, press any key**, for example a letter.

**4.** Load cell calibration is **required**, do not print without it. It is offered in the menu at the end of the install, or run it manually:

```
./calibrate_loadcell.sh
```

The box does not need calibration.

**5.** The config uses the stock QIDI PID values. For your own printer: `PID_CALIBRATE HEATER=extruder TARGET=250`, `PID_CALIBRATE HEATER=heater_bed TARGET=100`, then `SAVE_CONFIG`.

## 3. Revert to stock

```
cd ~/Q2_mainline_install
```

All boards at once (MAIN → THR → BOX):

```
./99-revert-to-stock.sh all
```

One at a time:

```
./99-revert-to-stock.sh main    # MAIN → stock (USB DFU)
./99-revert-to-stock.sh thr     # THR → stock (UART, up to 8 attempts)
./99-revert-to-stock.sh box     # BOX → stock (COLOR BOOT, no power cycle)
```

Check the THR and BOX firmware versions:

```
./99-revert-to-stock.sh check
```

Bootloader entry mode is the second argument to `main`, `thr`, `box` or `all`:

```
./99-revert-to-stock.sh main          # auto: detects whether the board is already in the bootloader or running
./99-revert-to-stock.sh main --normal # the board is running, the script puts it into the bootloader
./99-revert-to-stock.sh main --dfu    # the board is already in the bootloader (put there by hand), flash right away
```

`no ok` lines with a retry while reverting THR are normal. Details: [99-revert-to-stock.md](../install/99-revert-to-stock.md).

## 4. If something goes wrong

| Symptom | What to do |
|---|---|
| Install output froze | press any key in the command prompt window |
| Toolhead does not respond | check the isolator: 3.3 V on both sides, TX and RX not swapped |
| MAIN does not flash | wait for DFU `28e9:0189` (it is a GD32, not an STM32). 🚨 Never use `mass-erase`, it kills the bootloader |
| Box disappeared | check the USB isolator and the box USB cable, then run `ls /dev/serial/by-id/` |
| `crowsnest: failed` | normal without a camera |
| Spool assignment lost | do not run `MMU_SPOOLMAN REFRESH=1` in `push` mode |
