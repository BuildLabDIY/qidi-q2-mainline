#!/usr/bin/env python3
"""Собирает рабочий printer.cfg: стоковая база + mainline-секции MisterSheikh."""
import re, os

# Стоковый printer.cfg, снятый с родного хоста QIDI. Переименовывать НЕ нужно —
# ищем по нескольким типовым путям, первый найденный и берём.
CANDIDATES = [
    "~/printer.cfg",                     # просто положили в домашнюю папку
    "~/stock/printer.cfg",
    "~/Q2_mainline_install/printer.cfg", # рядом с комплектом
    "~/printer_stock_base.cfg",          # запасное имя, если уже переименовали
    "~/Q2_mainline_install/stock_default/printer.cfg",  # штатный базовый из комплекта, если свой не положили
]

def find_base():
    for p in CANDIDATES:
        full = os.path.expanduser(p)
        if os.path.isfile(full):
            return full
    raise SystemExit(
        "Не найден стоковый printer.cfg. Положите его в один из путей:\n  "
        + "\n  ".join(CANDIDATES)
        + "\n\nСнять с родного хоста QIDI:\n"
        "  scp mks@<IP_принтера>:~/printer_data/config/printer.cfg ~/"
    )

BASE = find_base()
MAIN = os.path.expanduser("~/Qidi_Q2_Mainline_Klipper/config_changes/printer.cfg")
OUT  = os.path.expanduser("~/printer_data/config/printer.cfg")
print("База (ваш стоковый конфиг):", BASE)

# Защита от повторного запуска: если подсунули уже собранный конфиг, второй проход
# испортит результат. Признак — ttyAMA0 (голова на GPIO-UART малины).
# ВНИМАНИЕ: [include MCU_ID.cfg] есть и в СТОКОВОМ конфиге QIDI — по нему отличать НЕЛЬЗЯ.
_probe = open(BASE, encoding="utf-8", errors="ignore").read()
if "/dev/ttyAMA0" in _probe:
    raise SystemExit(
        "Файл %s — это УЖЕ собранный mainline-конфиг, а не стоковый.\n"
        "Нужен исходный printer.cfg с родного хоста QIDI (там [mcu THR] с ttyS4)." % BASE
    )

def sections(text):
    """Разбить конфиг на [секция] -> тело."""
    out, cur, buf = {}, None, []
    for line in text.splitlines(True):
        m = re.match(r"^\[([^\]]+)\]", line)
        if m:
            if cur: out[cur] = "".join(buf)
            cur, buf = m.group(1), [line]
        elif cur:
            buf.append(line)
    if cur: out[cur] = "".join(buf)
    return out

base = open(BASE, encoding="utf-8").read()
over = sections(open(MAIN, encoding="utf-8").read())

# 1) Секции mainline заменяют одноимённые стоковые; отсутствующие — ДОБАВЛЯЮТСЯ в конец.
#    Важно: [load_cell_probe] в стоке НЕ существует (там [probe_air]) — без добавления
#    тензо-проба молча не поднимется (объекта load_cell_probe просто не будет).
bs = sections(base)

# Параметры нагревателей, которых НЕТ в mainline-секциях, но которые Klipper требует.
# PID индивидуален (свой хотэнд/стол у каждого) — переносим ИЗ ВАШЕГО стока,
# иначе старт падает с "Option 'control' in section 'extruder' must be specified".
KEEP_KEYS = ("control", "pid_kp", "pid_ki", "pid_kd", "pid_Kp", "pid_Ki", "pid_Kd",
             "max_power", "min_temp", "max_temp", "pwm_cycle_time")

def merge_missing(old_body, new_body):
    """Дописать в новую секцию те ключи из старой, которых в ней нет."""
    if not old_body:
        return new_body
    have = set()
    for ln in new_body.splitlines():
        if ":" in ln and not ln.strip().startswith("#"):
            have.add(ln.split(":")[0].strip().lower())
    tail = []
    for ln in old_body.splitlines():
        s = ln.strip()
        if not s or s.startswith("#") or s.startswith("["):
            continue
        key = re.split(r"[:=]", s)[0].strip()
        if key.lower() in [k.lower() for k in KEEP_KEYS] and key.lower() not in have:
            tail.append(re.sub(r"\s*[:=]\s*", ": ", s, count=1))
    if tail:
        return new_body.rstrip() + "\n" + "\n".join(tail) + "\n"
    return new_body

replaced, added, merged = [], [], []
for name, body in over.items():
    # [mcu] (MAIN) НЕ переносим: его serial индивидуален и живёт в MCU_ID.cfg.
    # Иначе в конец файла уедет чужой serial и получится дубль include.
    if name == "mcu":
        continue
    if name in bs:
        newb = body
        if name.startswith("extruder") or name.startswith("heater"):
            newb = merge_missing(bs[name], body)
            if newb != body:
                merged.append(name)
        base = base.replace(bs[name], newb); replaced.append(name)
    else:
        base = base.rstrip() + "\n\n" + body.rstrip() + "\n"
        added.append(name)

# 2) QIDI-измы, которых mainline не знает
fixes = []
# [include KAMP_Settings.cfg] — в стоке KAMP лежит в корне конфигов, установщик кладёт его в KAMP/
if re.search(r"^\[include KAMP_Settings\.cfg\]", base, flags=re.M):
    base = re.sub(r"^\[include KAMP_Settings\.cfg\]", "[include KAMP/KAMP_Settings.cfg]", base, flags=re.M)
    fixes.append("KAMP_Settings.cfg -> KAMP/KAMP_Settings.cfg")
# [gcode_macro_break] — секция стока QIDI 1.0.x, mainline её не знает
if re.search(r"^\[gcode_macro_break\]", base, flags=re.M):
    base = re.sub(r"^\[gcode_macro_break\]", "#[gcode_macro_break]   # QIDI-only, mainline не знает", base, flags=re.M)
    fixes.append("[gcode_macro_break] закомментирован")
# [include plr.cfg] — скрипты сохранения печати QIDI, в mainline нет
if "[include plr.cfg]" in base:
    base = base.replace("[include plr.cfg]", "#[include plr.cfg]   # QIDI-only, mainline не знает")
    fixes.append("plr.cfg закомментирован")
# [motor_constants] — QIDI-расширение
base2 = re.sub(r"^\[motor_constants[^\]]*\]\n(?:(?!\[).*\n)*", 
               lambda m: "".join("#"+l+"\n" for l in m.group(0).rstrip().splitlines())+"\n", 
               base, flags=re.M)
if base2 != base: base = base2; fixes.append("[motor_constants] закомментирован")
# endstop_pin_reverse — QIDI-only директива
base2 = re.sub(r"^(endstop_pin_reverse:.*)$", r"#\1   # QIDI-only", base, flags=re.M)
if base2 != base: base = base2; fixes.append("endstop_pin_reverse закомментирован")
# [probe_air] -> load_cell_probe (секция уже пришла из mainline-конфига)
base2 = re.sub(r"^\[probe_air\]\n(?:(?!\[).*\n)*", 
               lambda m: "".join("#"+l+"\n" for l in m.group(0).rstrip().splitlines())+"\n", 
               base, flags=re.M)
if base2 != base: base = base2; fixes.append("[probe_air] закомментирован (замена: [load_cell_probe])")
# [include box.cfg] — box_stepper/box_extras/box_rfid в mainline не существуют.
# Klipper их молча игнорирует, НО [heater_generic heater_box0] с sensor_type: AHT20_F
# роняет старт с "Unknown temperature sensor". Боксом рулит Happy Hare (файл 03).
if "[include box.cfg]" in base and "#[include box.cfg]" not in base:
    base = base.replace("[include box.cfg]",
                        "#[include box.cfg]   # mainline не знает box_* — боксом рулит Happy Hare")
    fixes.append("box.cfg закомментирован (боксом рулит Happy Hare)")

# 2.05) QIDI-only макросы, которых на mainline НЕТ -> "Unknown command" при каждом старте.
# DISABLE_ALL_SENSOR / ENABLE_ALL_SENSOR были реализованы на родном хосте QIDI.
# AUTO_RELOAD_FILAMENT — вообще в закрытом QIDI-софте (client), не в Klipper:
# определения нет ни на родном хосте, ни в заводском дампе прошивки.
base2 = re.sub(r"^(\s*)(DISABLE_ALL_SENSOR|ENABLE_ALL_SENSOR)\s*$",
               r"\1#\2   # QIDI-only, на mainline макроса НЕТ",
               base, flags=re.M)
if base2 != base: base = base2; fixes.append("DISABLE/ENABLE_ALL_SENSOR закомментированы")

# AUTO_RELOAD_FILAMENT внутри runout_gcode: убираем весь jinja-блок, оставляя M118.
# ВАЖНО: секция [filament_switch_sensor] должна остаться БЕЗ вложенных '#'-строк,
# иначе ломается её комментирование в box_toggle.sh (set_fsensor).
base2 = re.sub(
    r"^\s*\{%\s*set can_auto_reload.*?\n\s*\{%\s*if can_auto_reload.*?\n\s*AUTO_RELOAD_FILAMENT\s*\n\s*\{%\s*endif\s*%\}\s*\n",
    "", base, flags=re.M | re.S)
if base2 != base: base = base2; fixes.append("AUTO_RELOAD_FILAMENT убран (QIDI-only, в закрытом софте)")

# 2.06) Макросы, без которых печать идёт НЕПРАВИЛЬНО (найдено на первой печати).
# M106/M107: у QIDI все вентиляторы именованные [fan_generic], безымянной [fan] нет,
#   поэтому штатный M106 из слайсера -> "Unknown command" -> ДЕТАЛЬ НЕ ОХЛАЖДАЕТСЯ.
#   QIDI выбирает вентилятор параметром P: P0=обдув детали, P2=вспомог., P3=камера, P4=Polar.
# M141/M191: температура камеры (критично для ABS/ASA).
# [gcode_arcs]: без неё Klipper не понимает G2/G3 -> дуги не отрисовываются.
def _add_slicer_macros(text):
    added = []
    if "[gcode_macro M106]" not in text:
        text = text.rstrip("\n") + """

[gcode_macro M106]
gcode:
    {% set p = params.P|default(0)|int %}
    {% if p == 2 and printer["fan_generic auxiliary_cooling_fan"] is defined %}
        {% if params.S is defined %}
            SET_FAN_SPEED FAN=auxiliary_cooling_fan SPEED={(params.S|float / 255.0)}
        {% else %}
            SET_FAN_SPEED FAN=auxiliary_cooling_fan SPEED=1
        {% endif %}
    {% endif %}
    {% if p == 0 and printer["fan_generic cooling_fan"] is defined %}
        {% if params.S is defined %}
            SET_FAN_SPEED FAN=cooling_fan SPEED={(params.S|float / 255.0)}
            SET_FAN_SPEED FAN=additional_fan SPEED={(params.S|float / 255.0)}
        {% else %}
            SET_FAN_SPEED FAN=cooling_fan SPEED=1
            SET_FAN_SPEED FAN=additional_fan SPEED=1
        {% endif %}
    {% endif %}
    {% if p == 3 and printer["fan_generic chamber_circulation_fan"] is defined %}
        {% if params.S is defined %}
            SET_FAN_SPEED FAN=chamber_circulation_fan SPEED={(params.S|float / 255.0)}
        {% else %}
            SET_FAN_SPEED FAN=chamber_circulation_fan SPEED=1
        {% endif %}
    {% endif %}
    {% if p == 4 and printer["output_pin Polar_cooler"] is defined %}
        {% if params.S is defined %}
            SET_PIN PIN=Polar_cooler VALUE={1 if (params.S|int / 255) > 0 else 0}
        {% else %}
            SET_PIN PIN=Polar_cooler VALUE=1
        {% endif %}
    {% endif %}

[gcode_macro M107]
gcode:
    SET_FAN_SPEED FAN=cooling_fan SPEED=0
    SET_FAN_SPEED FAN=additional_fan SPEED=0
"""
        added.append("M106/M107 (обдув детали)")
    if "[gcode_macro M141]" not in text:
        text = text.rstrip("\n") + """

[gcode_macro M141]
gcode:
    {% if printer["heater_generic chamber"] is defined %}
        {% set s = params.S|float %}
        SET_HEATER_TEMPERATURE HEATER=chamber TARGET={([s, 65]|min)}
    {% endif %}

[gcode_macro M191]
gcode:
    {% if printer["heater_generic chamber"] is defined %}
        {% set s = params.S|float %}
        M141 {% for p in params %}{'%s%s' % (p, params[p])}{% endfor %}
        {% if s != 0 %}
            TEMPERATURE_WAIT SENSOR="heater_generic chamber" MINIMUM={([s, 65]|min)-2}
        {% endif %}
    {% endif %}
"""
        added.append("M141/M191 (температура камеры)")
    if "[gcode_arcs]" not in text:
        text = text.rstrip("\n") + """

[gcode_arcs]
resolution: 1.0
"""
        added.append("[gcode_arcs] (дуги G2/G3)")
    return text, added

base, _added = _add_slicer_macros(base)
for a in _added:
    fixes.append("добавлен " + a)

# 2.1) [controller_fan board_fan]: минимальные обороты в простое.
# board_fan охлаждает и малину (RPi) — без обдува CPU греется до ~60C.
# idle_speed держит вентилятор на 40% когда моторы простаивают, idle_timeout
# сделан огромным, чтобы 40% держались практически всегда. Плюс cycle_time 25 кГц.
# Вставляем idle_speed/idle_timeout в секцию, если их там ещё нет.
def _add_board_fan_idle(text):
    m = re.search(r"^\[controller_fan board_fan\]\n((?:(?!\[).*\n)*)", text, flags=re.M)
    if not m:
        return text, False
    body = m.group(1)
    # частота ШИМ 25 кГц: за пределом слышимости, вентилятор не свистит (сток 0.01 = 100 Гц)
    cyc_changed = False
    if re.search(r"^cycle_time:", body, flags=re.M):
        nb = re.sub(r"^cycle_time:.*$", "cycle_time:0.00004", body, flags=re.M)
        if nb != body:
            body, cyc_changed = nb, True
    else:
        body = body.rstrip(chr(10)) + chr(10) + "cycle_time:0.00004" + chr(10)
        cyc_changed = True
    if "idle_speed" in body:
        if cyc_changed:
            return text[:m.start(1)] + body + text[m.end(1):], True
        return text, False   # уже задано — не трогаем
    # добавляем строки перед первой пустой строкой/концом секции, после известных ключей
    add = "idle_speed: 0.4\nidle_timeout: 9999999999999999999999\n"
    new_body = body.rstrip("\n") + "\n" + add + "\n"
    return text[:m.start(1)] + new_body + text[m.end(1):], True

base2, done = _add_board_fan_idle(base)
if done:
    base = base2
    fixes.append("board_fan: idle_speed 0.4 + cycle_time 25кГц (охлаждение RPi, тихий ШИМ)")

# 2.5) Пути родного хоста QIDI -> пути нового хоста.
# В стоке пользователь называется mks, у нас обычно klipper. Больше всего это
# бьёт по [save_variables] filename= — Klipper падает с
# "Internal error during connect: No such file or directory: /home/mks/...".
home = os.path.expanduser("~")
if "/home/mks/" in base:
    base = base.replace("/home/mks/", home.rstrip("/") + "/")
    fixes.append("пути /home/mks/ -> %s/" % home.rstrip("/"))

base = re.sub(r"(?m)^(\[output_pin )beeper\]", r"\1_beeper]", base)
base = re.sub(r"\bPIN=(?:beeper)\b", "PIN=_beeper", base)
base = re.sub(r"""(["']output_pin )beeper(["'])""", r"\1_beeper\2", base)

# 3) MCU: MAIN через include, THR на GPIO-UART
base = re.sub(r"^\[mcu\]\n(?:(?!\[).*\n)*", "[include MCU_ID.cfg]\n\n", base, flags=re.M)
base = base.replace("serial: /dev/ttyS4", "serial: /dev/ttyAMA0")
if "[include MCU_ID.cfg]" not in base:
    base = "[include MCU_ID.cfg]\n\n" + base

# 4) ★ AUTOSAVE-БЛОК ОБЯЗАН БЫТЬ ПОСЛЕДНИМ В ФАЙЛЕ.
# Klipper дописывает калибровки (counts_per_gram, z_offset, bed_mesh, PID)
# в блок "#*# <--- SAVE_CONFIG --->" в конце printer.cfg. Если ниже него
# окажется хоть одна обычная секция (а шаг 1 дописывает недостающие вроде
# [load_cell_probe] именно в конец), Klipper считает конфиг повреждённым:
#   "Existing config autosave is corrupted. Can't complete SAVE_CONFIG"
# Калибровка при этом живёт только в памяти и теряется при перезагрузке.
m = re.search(r"^#\*# <-+ SAVE_CONFIG -+>", base, flags=re.M)
if m:
    head, tail = base[:m.start()], base[m.start():]
    # из хвоста вынимаем всё, что НЕ является строкой autosave
    auto, stray = [], []
    for line in tail.splitlines(True):
        (auto if (line.startswith("#*#") or not line.strip()) else stray).append(line)
    if stray:
        base = head.rstrip() + "\n\n" + "".join(stray).strip("\n") + "\n\n" \
               + "".join(auto).strip("\n") + "\n"
        fixes.append("autosave-блок перенесён в конец файла (иначе SAVE_CONFIG откажет)")

open(OUT, "w", encoding="utf-8").write(base)
print("Заменено секций из mainline-конфига:", len(replaced))
for r in replaced: print("   ", r)
print("ДОБАВЛЕНО секций (в стоке их нет):", len(added))
for a in added: print("   ", a)
if merged:
    print("Донесены параметры из вашего стока (PID и пр.):")
    for m in merged: print("   ", m)
print("QIDI-измы:")
for f in fixes: print("   ", f)
