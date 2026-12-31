# 99 — Reverting all 3 MCUs to stock QIDI firmware

Returns MAIN, THR and BOX to the factory QIDI firmware. You need it if you:
- want to return the printer to its stock state (sale, warranty, going back to the stock host);
- **are preparing the printer for an install from scratch** (clean OS + the whole path again) — then the MCUs must be
  on stock so the new system goes through the full transition again.

> **Same method as flashing to mainline** (stock bootloaders, no ST-Link), only stock binaries are written
> instead of mainline. Tested in both directions.

---

## What you need

Everything is already in the kit, nothing needs to be downloaded or unpacked:
- **Stock firmware** in `Q2_mainline_install/stock_firmware/`:
  - `QD_Q2_MCU` — MAIN (GD32F425), 46740 bytes
  - `QD_Q2_THR` — toolhead (GD32F303), 34780 bytes
  - `mcu_box_to_v2_1.1.3.bin` — box (STM32F401), 33776 bytes
- **UART tools** in `Q2_mainline_install/qidi_uart_tools/` (`hid-flash`, `serial_com`,
  `serial_com_dict`, `zlib_decompress`) — the script picks them up from the kit itself.

The script is self-contained: it works **right after copying the kit**, even before `install-all.sh`.

---

## 🎯 QUICK PATH — one MCU at a time (recommended)

Revert the boards **one by one**, checking each. Order: MAIN → THR → BOX.

```bash
cd ~/Q2_mainline_install
```

**1) MAIN → stock** (USB DFU, ~30 s):
```bash
./99-revert-to-stock.sh main
```
Success: `File downloaded successfully`, then the script reports that MAIN is on stock. by-id becomes `usb-Klipper_QIDI_MAIN_V2_*`.

**2) THR → stock** (UART hid-flash, up to 8 attempts — the handshake is flaky, that is normal):
```bash
./99-revert-to-stock.sh thr
```
⚠️ `no ok` lines followed by a retry are **normal**, the script retries by itself. If it did not flash in 8 attempts,
just **run the command again** (the toolhead is fine, no need to power off).

**3) BOX → stock** (serial_com → COLOR BOOT → hid-flash, up to 5 attempts):
```bash
./99-revert-to-stock.sh box
```
⚠️ The COLOR BOOT window is short and hid-flash often fails on the first try — the script **retries by itself** (up to 5).
Success: by-id becomes `usb-Klipper_QIDI_BOX_V2_*`. 🚨 Use only `serial_com`, **never**
`dfu-util`/`flashtool -r`/`leave` (they move the box to df11 and hang the board).

**4) Check** — all 3 on stock:
```bash
./99-revert-to-stock.sh check
```
by-id: `QIDI_MAIN_V2` + `QIDI_BOX_V2` (stock). THR/BOX on stock do not always answer over the console —
**by-id is more reliable**: mainline = `stm32f407xx`/`stm32f401xc`, stock = `QIDI_MAIN_V2`/`QIDI_BOX_V2`.

> There is also an "all at once" command: `./99-revert-to-stock.sh all` (MAIN→THR→BOX in a row). But for the
> first revert it is better to go **one by one** — that way you see the result for each board.

---

## Manual path (if you want control over every command)

Optionally check the firmware vectors (both with base 0x08008000):
```bash
od -A d -t x4 -N 8 ~/Q2_mainline_install/stock_firmware/QD_Q2_THR    # SP=20005000  Reset=0800b7c1
od -A d -t x4 -N 8 ~/Q2_mainline_install/stock_firmware/QD_Q2_MCU
```

### §1 MAIN → stock (USB DFU)

```bash
MAIN=$(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 | head -1)   # currently mainline
~/klippy-env/bin/python ~/katapult/scripts/flashtool.py -d "$MAIN" -r   # into the bootloader
sleep 4
sudo dfu-util -l | grep -i '28e9:0189'    # ⚠️ sudo is REQUIRED — without it you get LIBUSB_ERROR_ACCESS!
sudo dfu-util -a 0 -s 0x08008000:leave -D ~/Q2_mainline_install/stock_firmware/QD_Q2_MCU
```

> ⚠️ **Gotcha (tested live):** `dfu-util -l` without `sudo` gives `LIBUSB_ERROR_ACCESS` and it looks
> as if DFU never appeared. Always use `sudo`. The board goes through two states: `28e9:018a` (MKS DRIVER_BOOT)
> → by itself after about a second → `28e9:0189` (GD32 ROM DFU). Wait for **0189** — that is the working DFU.
> After `File downloaded successfully` MAIN reboots into the stock application by itself
> (`usb-Klipper_QIDI_MAIN_V2_*` in by-id).

### §2 THR → stock (UART hid-flash)

```bash
sudo systemctl stop klipper; sleep 2
cd ~
# a fresh dictionary is REQUIRED — the reset msgid depends on the current firmware!
./serial_com_dict /dev/ttyAMA0
./zlib_decompress
raw=$(python3 -c "import json;d=json.load(open('dict.json'));print([v for k,v in d['commands'].items() if k=='reset'][0])")
msgid=$(( raw < 0 ? 128 + raw : raw ))
echo "reset msgid=$msgid"                        # 111 from mainline; 88 from stock
./serial_com /dev/ttyAMA0 --cmd=$msgid
sleep 2
./hid-flash ~/Q2_mainline_install/stock_firmware/QD_Q2_THR /dev/ttyAMA0    # expect pkg_cnt: 34 → Done! → Sending <End>
```

> ⚠️ **Success is only `Sending <End>` without `no ok receive`.** You can NOT judge by the word `Finish` —
> it is printed on errors too. The stock image is **`pkg_cnt: 34`** (mainline = 40).
> On failure just repeat the block with a fresh `serial_com_dict` — no need to power off the printer.

Check that THR is on stock:
```bash
timeout 6 ~/klippy-env/bin/python ~/klipper/klippy/console.py -b 500000 /dev/ttyAMA0 </dev/null 2>&1 | grep Loaded
# stock: "Loaded 124 commands (KLP_MCU_THR_V2_1.0.5 / ...)"   ← stock firmware
```

---

## §3 Returning the host to stock

The MCUs are now stock, but the host is a Pi with the mainline stack. To make the printer work under the stock QIDI system again:
- **put the stock SD card** back into the stock QIDI host (Rockchip AP board), or
- if you only need stock MCUs for another host, use them as intended.

> Stock MCU firmware **will not work** with the mainline config on the Pi (Klipper will not bring up
> the stock THR — it is a different firmware). Between "MCUs on stock" and "host on stock" the printer does not work —
> that is normal for this procedure.

---

## Key fact (why the msgid differs)

The `reset` command has a different numeric tag in the dictionary depending on the firmware:
- **mainline** Klipper: `reset` = −17 (negative tag) → correction `128 + (−17) = 111`
- **stock** QIDI: `reset` = 88 (positive) → stays 88

That is why `serial_com_dict` (a fresh dictionary) runs **every time before reset** — otherwise the msgid
comes from the previous firmware and reset does not move the chip into the bootloader (`no ok receive`).
