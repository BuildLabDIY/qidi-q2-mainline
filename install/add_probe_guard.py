#!/usr/bin/env python3
# add_probe_guard.py - добавляет гейт калибровки тензо-пробы в gcode_macro.cfg.
#
# ЗАЧЕМ: если тензо-проба НЕ откалибрована (is_calibrated=False), команда PROBE
# не ловит касание -> стол едет ВВЕРХ до упора В СОПЛО. Наблюдалось вживую:
# Z_TILT_ADJUST в PRINT_START отправил стол в сопло до калибровки.
#
# ЧТО ДЕЛАЕТ: вставляет макрос [gcode_macro _CHECK_PROBE_CALIBRATED], который
# при is_calibrated=False аварийно останавливает выполнение (action_raise_error),
# и зовёт его перед КАЖДЫМ PROBE - в _HOME_Z (все Z-хоминги через homing_override
# идут сюда) и в PRINT_START (перед PROBE + Z_TILT_ADJUST).
#
# Идемпотентно: если гейт уже есть - ничего не делает.

import os
import sys

DST = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/printer_data/config/gcode_macro.cfg")

s = open(DST, encoding="utf-8").read()

if "_CHECK_PROBE_CALIBRATED" in s:
    print("  гейт калибровки: уже есть")
    sys.exit(0)

err = ("Load cell probe NOT calibrated - run ./calibrate_loadcell.sh first. "
       "Z homing/probe/Z_TILT aborted to protect nozzle.")

guard = (
    "[gcode_macro _CHECK_PROBE_CALIBRATED]\n"
    "# Аварийный стоп, если тензо-проба НЕ откалибрована: иначе PROBE не ловит\n"
    "# касание и стол едет ВВЕРХ в сопло. Перед КАЖДЫМ PROBE / Z_TILT / G28 Z.\n"
    "gcode:\n"
    "    {% if not printer.load_cell_probe.is_calibrated %}\n"
    "        { action_raise_error(\"" + err + "\") }\n"
    "    {% endif %}\n\n"
)

done = []

# 1) вставить макрос-гейт перед первым макросом
a1 = "[gcode_macro _HOME_Z_FROM_LAST_PROBE]"
if a1 in s:
    s = s.replace(a1, guard + a1, 1)
    done.append("макрос")

# 2) вызвать гейт в начале _HOME_Z (все Z-хоминги идут через него)
a2 = "[gcode_macro _HOME_Z]\ngcode:\n    SET_GCODE_OFFSET Z=0"
if a2 in s:
    s = s.replace(
        a2,
        "[gcode_macro _HOME_Z]\ngcode:\n    _CHECK_PROBE_CALIBRATED\n"
        "    SET_GCODE_OFFSET Z=0",
        1)
    done.append("_HOME_Z")

# 3) вызвать гейт в PRINT_START перед PROBE/Z_TILT_ADJUST
a3 = "    # Tap and home z via PROBE command\n    PROBE"
if a3 in s:
    s = s.replace(
        a3,
        "    # ГЕЙТ: не пробить, если проба не откалибрована (стол в сопло)\n"
        "    _CHECK_PROBE_CALIBRATED\n"
        "    # Tap and home z via PROBE command\n    PROBE",
        1)
    done.append("PRINT_START")

open(DST, "w", encoding="utf-8", newline="\n").write(s)
print("  гейт калибровки тензо-пробы:", ", ".join(done) if done else "(точки не найдены)")
