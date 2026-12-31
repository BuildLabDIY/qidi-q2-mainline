# Stock QIDI Q2 configs (reference)

Source: https://github.com/53Aries/Q2-Firmware/tree/main/printer_data/config
A full dump of the stock Q2 firmware. Downloaded 2026-08-21.

## Why it is here

A reference to compare against: what exactly the STOCK system does, before any mainline changes.
Especially useful for the print start sequence and nozzle cleaning.

## Key macros

| Macro | Line | What it does |
|---|---|---|
| `CLEAR_NOZZLE` | 57 | heat up -> purge 80 mm -> part fan -> cool down to 140 -> wipe on the scraper |
| `MOVE_TO_TRASH` | 167 | move to the waste area via Y270 |
| `PRINT_START` | 213 | full start sequence |
| `CUT_FILAMENT_1` | 771 | cut with the knife: X15/Y0.5, presses X-0.5 three times |
| `M603` | 792 | unload: retract 10 -> CUT -> waste bin -> pull out 60 |
| `M604` | 831 | load: heat up -> waste bin -> E80 F400 |

## Stock nozzle purge (CLEAR_NOZZLE)

```
MOVE_TO_TRASH
M109 S250              heat up
G1 E5  F80             start slowly
G1 E80 F300            ★ PURGE 80 mm
G1 E-2 F200            retract
M106 S255              part fan 100%
M104 S140              cool down
TEMPERATURE_WAIT MAXIMUM={hotendtemp-30}   plastic sets
X103<->X90  x5         sawing moves on the scraper
X114<->X100 x7
X103<->X90  x5
brush X180<->X164 at Z-1.5
```

## How our stock_print_start.cfg differs

1. Added `MMU_START_LOAD_INITIAL_TOOL` (on stock the filament is already loaded)
2. Added explanatory comments
3. Slightly fewer sawing moves at the end

Everything else is 1:1 with the factory version.
