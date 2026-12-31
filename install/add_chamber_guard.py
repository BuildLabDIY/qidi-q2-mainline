#!/usr/bin/env python3
# add_chamber_guard.py - подключает интерлок нагрева камеры в printer.cfg.
#
# ЗАЧЕМ: греть камеру (heater_generic chamber) можно ТОЛЬКО при Z 0..229.
# На Z ~230..256 стол перекрывает сопло нагревателя камеры -> некорректная
# работа / локальный перегрев стола. Сам интерлок лежит в отдельном файле
# chamber_heat_guard.cfg (перехват SET_HEATER_TEMPERATURE через rename_existing).
#
# ЧТО ДЕЛАЕТ: добавляет строку [include chamber_heat_guard.cfg] в printer.cfg.
# Ставит её сразу после [include gcode_macro.cfg]; если такой строки нет -
# после последнего [include ...]; если [include]-ов нет вовсе - в начало файла.
#
# УСТОЙЧИВО К ПУБЛИКАЦИИ: работает при любом источнике printer.cfg (и когда он
# скопирован из config_ready, и когда собран из стокового файла пользователя),
# поэтому include не потеряется, если printer.cfg перестанут катать целиком.
#
# Идемпотентно: если include уже есть - ничего не делает.

import os
import sys

DST = sys.argv[1] if len(sys.argv) > 1 else os.path.expanduser(
    "~/printer_data/config/printer.cfg")

INC = "[include chamber_heat_guard.cfg]"

s = open(DST, encoding="utf-8").read()

if "chamber_heat_guard.cfg" in s:
    print("  интерлок камеры: include уже есть")
    sys.exit(0)

lines = s.splitlines(keepends=True)

# 1) сразу после [include gcode_macro.cfg]
anchor = "[include gcode_macro.cfg]"
pos = None
for i, ln in enumerate(lines):
    if ln.strip() == anchor:
        pos = i + 1
        where = "после gcode_macro.cfg"
        break

# 2) иначе после последней строки [include ...]
if pos is None:
    last_inc = None
    for i, ln in enumerate(lines):
        if ln.lstrip().startswith("[include ") and ln.rstrip().endswith("]"):
            last_inc = i
    if last_inc is not None:
        pos = last_inc + 1
        where = "после последнего [include]"

# 3) иначе в начало файла
if pos is None:
    pos = 0
    where = "в начало файла"

lines.insert(pos, INC + "\n")
open(DST, "w", encoding="utf-8", newline="\n").write("".join(lines))
print("  интерлок камеры: include добавлен (%s)" % where)
