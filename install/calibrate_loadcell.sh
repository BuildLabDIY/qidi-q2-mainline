#!/bin/bash
# =============================================================================
#  calibrate_loadcell.sh - калибровка тензо-пробы (load cell, CS1237) QIDI Q2
#
#  Интерактивный: ведёт по шагам, ждёт ваших действий у принтера.
#
#  ЧТО НУЖНО:
#    * КУХОННЫЕ ВЕСЫ С ПРЕДЕЛОМ НЕ МЕНЕЕ 500 г
#      (нужно выдать не менее 460 г нагрузки - на меньших весах упрётесь
#       в их потолок раньше, чем наберёте нужное усилие)
#    * доступ к столу принтера руками
#
#  ЗАПУСК:  ./calibrate_loadcell.sh
# =============================================================================
#
#  ПОЧЕМУ НУЖНЫ ИМЕННО ВЕСЫ, А НЕ "ГРУЗ ИЗВЕСТНОЙ МАССЫ":
#  Груз, зажатый между жёстким столом и жёстким соплом, создаёт силу, НЕ равную
#  своему весу - она зависит от того, насколько сильно вы продавите. Весы же
#  показывают реальную силу в моменте. Поэтому кладём на стол именно весы.
#
#  ГЛАВНАЯ ЛОВУШКА - "курица и яйцо":
#  Чтобы подвести стол к соплу, нужно двигать Z. Klipper запрещает движение, пока
#  ось не отхоумлена. А G28 Z на Q2 идёт через PROBE по тензе - которая ещё не
#  калибрована. Попытка отхоумить = сопло воткнётся в стол.
#  Выход: SET_KINEMATIC_POSITION - объявляет позицию известной, ничего не двигая.
#  У Q2 НЕТ физического концевика Z (endstop_pin: PC3 - пин-ЗАГЛУШКА).
#
#  ЗНАКИ Z НА Q2 (проверено):  +Z = стол ВНИЗ (от сопла),  -Z = стол ВВЕРХ (к соплу)
# =============================================================================
set -u
API="http://localhost:7125"
CFG="$HOME/printer_data/config"

q() {
    local s
    s=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")
    curl -s --max-time 300 -X POST "$API/printer/gcode/script?script=$s" >/dev/null
}
state() { curl -s "$API/printer/info" | python3 -c "import sys,json;print(json.load(sys.stdin)['result']['state'])" 2>/dev/null; }
zpos()  { curl -s "$API/printer/objects/query?toolhead" | python3 -c "
import sys,json
try: print('%.2f' % json.load(sys.stdin)['result']['status']['toolhead']['position'][2])
except Exception: print('?')"; }
homed() { curl -s "$API/printer/objects/query?toolhead" | python3 -c "
import sys,json
try: print(json.load(sys.stdin)['result']['status']['toolhead'].get('homed_axes') or 'нет')
except Exception: print('?')"; }
lc() {   # текущее показание тензы в % (сырое, до калибровки)
    curl -s "$API/printer/objects/query?load_cell_probe" | python3 -c "
import sys,json
try:
    d=json.load(sys.stdin)['result']['status']['load_cell_probe']
    print('is_calibrated=%s' % d.get('is_calibrated'))
except Exception: print('нет объекта load_cell_probe')"
}
ask() { printf '%s' "$1"; read -r REPLY </dev/tty; }

echo "=============================================="
echo " КАЛИБРОВКА ТЕНЗО-ПРОБЫ (load cell) QIDI Q2"
echo "=============================================="

# ---------- проверки ----------------------------------------------------------
[ "$(state)" = "ready" ] || { echo "!! Klipper не в состоянии ready (сейчас: $(state))"; exit 1; }
curl -s "$API/printer/objects/query?load_cell_probe" | grep -q load_cell_probe \
    || { echo "!! нет секции [load_cell_probe] в printer.cfg"; exit 1; }
echo "  Klipper: ready,  $(lc)"

# ---------- шаг 0: макросы ZUP/ZDN --------------------------------------------
if ! curl -s "$API/printer/objects/list" | grep -q '"gcode_macro ZUP"'; then
    echo ""
    echo "[0] Добавляю макросы ZUP/ZDN (микро-подвод стола)..."
    cat >> "$CFG/gcode_macro.cfg" <<'EOF'

##### Микро-шаг Z для калибровки тензы (стол к соплу / от сопла) #####
# ВНИМАНИЕ: + Z = стол ВНИЗ (от сопла), - Z = стол ВВЕРХ (к соплу)
[gcode_macro ZUP]
description: Стол ВВЕРХ к соплу на 0.05мм (или D=<мм>)
gcode:
    {% set d = params.D|default(0.05)|float %}
    G91
    G1 Z-{d} F120
    G90
    M400
    RESPOND MSG="Z вверх (к соплу) на {d}мм -> Z={printer.toolhead.position[2]}"

[gcode_macro ZDN]
description: Стол ВНИЗ от сопла на 0.05мм (или D=<мм>)
gcode:
    {% set d = params.D|default(0.05)|float %}
    G91
    G1 Z{d} F120
    G90
    M400
    RESPOND MSG="Z вниз (от сопла) на {d}мм -> Z={printer.toolhead.position[2]}"
EOF
    sudo systemctl restart klipper
    printf "    жду Klipper"
    for i in $(seq 1 40); do
        if [ "$(state)" = "ready" ]; then printf " ready\n"; break; fi
        printf "."; sleep 5
    done
    [ "$(state)" = "ready" ] || { echo "!! Klipper не поднялся"; exit 1; }
else
    echo "  Макросы ZUP/ZDN: уже есть"
fi

# ---------- шаг 1: разблокировать Z -------------------------------------------
echo ""
echo "=============================================="
echo " [1] Подготовка: отвести стол и вывести голову в центр"
echo "=============================================="
echo "  Klipper не даст двигать Z без хоминга, а G28 Z пошёл бы PROBE'ом"
echo "  по НЕкалиброванной тензе (сопло воткнулось бы в стол)."
echo "  Поэтому объявляем позицию известной, ничего не двигая."
echo ""

# Объявляем Z условно. Точное значение не важно: тенза не калибрована, реальную
# высоту всё равно ловим глазами при подводе. Важно лишь, чтобы хватило хода
# вниз на отвод и вверх на подвод.
q "SET_KINEMATIC_POSITION X=135 Y=135 Z=100"; sleep 2

# Прямой g-code + M400 (возвращается ровно по факту завершения движения),
# а не макрос ZDN с фиксированной паузой.
# Знаки на Q2: +Z = стол ВНИЗ (от сопла), -Z = стол ВВЕРХ (к соплу).
printf "  отвожу стол вниз на 50мм ... "
q "G91
G1 Z50 F900
G90
M400"
printf "Z=%s\n" "$(zpos)"

# Хоуминг XY: без него голова стоит там, где её оставила прошлая операция,
# и весы пришлось бы подставлять наугад.
#
# ★ Хомим ВСЕГДА, не проверяя homed_axes: SET_KINEMATIC_POSITION выше сама
#   выставляет флаг set_homed=xyz, поэтому проверка "$(homed)" != "xyz" всегда
#   ложна и хоуминг молча пропускался. Реального-то хоуминга не было -
#   координаты объявлены условно.
echo "  хомлю XY (sensorless, тензу не трогает)"
for ax in Y X Y; do
    printf "        G28 %s ... " "$ax"
    q "G28 $ax
M400"
    printf "ok\n"
done
printf "  вывожу голову в центр стола ... "
q "G90
G1 X135 Y135 F7800
M400"
printf "ok\n"
# G28 X/Y сбрасывает флаг хоуминга Z (на чистой установке ловили
# "Must home axis first" на подводе) - объявляем Z заново, на текущей высоте.
Z_NOW="$(zpos)"; [ "$Z_NOW" = "?" ] && Z_NOW=150
q "SET_KINEMATIC_POSITION X=135 Y=135 Z=$Z_NOW"; sleep 1

# ---------- шаг 2: весы --------------------------------------------------------
echo ""
echo "=============================================="
echo " [2] Поставьте весы"
echo "=============================================="
echo "  1) Положите кухонные весы на стол, ПОД СОПЛО."
echo "     ⚠️ ПРЕДЕЛ ВЕСОВ - НЕ МЕНЕЕ 500 г: понадобится выдать ~460 г."
echo "  2) Включите их и обнулите (tare на самих весах)."
echo "  3) Сопло пока НЕ должно касаться весов."
echo ""
echo "  ⚠️ Кухонные весы АВТО-ВЫКЛЮЧАЮТСЯ, и при включении ПОД нагрузкой"
echo "     тарируются в 0. Если моргнули - отведите стол (ZDN D=2),"
echo "     дождитесь стабильного нуля и подводите заново."
echo ""

# Весы бывают высокие, и места между соплом и столом может не хватить.
# Даём опустить стол прямо здесь, не выходя из скрипта: макросы ZUP/ZDN
# уже созданы на шаге 0.
while true; do
    printf "  Z=%s | Весы стоят, сопло не касается? (y/n): " "$(zpos)"
    read -r YN </dev/tty
    case "$YN" in
        y|Y) break ;;
        n|N)
            echo "     Опускаю стол, чтобы поставить весы."
            printf "     На сколько мм опустить? [Enter = 30]: "
            read -r D </dev/tty
            [ -z "$D" ] && D=30
            case "$D" in
                ''|*[!0-9.]*) echo "     !! введите число, например 30"; continue ;;
            esac
            printf "     опускаю на %sмм ... " "$D"
            q "ZDN D=$D
M400"
            printf "Z=%s\n" "$(zpos)"
            ;;
        *) echo "     введите y или n" ;;
    esac
done

# ---------- шаг 3: TARE --------------------------------------------------------
echo ""
echo "=============================================="
echo " [3] TARE - запомнить нулевую линию датчика"
echo "=============================================="
q "LOAD_CELL_CALIBRATE"; sleep 3
q "TARE"; sleep 3
grep -i "tare value" "$HOME/printer_data/logs/klippy.log" | tail -1 | sed 's/^/  /'
echo "  (норма для Q2: около -5.7%; если сильно иначе - проверьте, не давит ли что-то на сопло)"

# ---------- шаг 4: подвод -------------------------------------------------------
echo ""
echo "=============================================="
echo " [4] Подвод стола к соплу"
echo "=============================================="
echo "  Вводите шаг в мм и Enter. Стол пойдёт ВВЕРХ к соплу."
echo "  Начинайте крупно (5), у самого сопла - по 0.05."
echo "  Команды:  5 / 1 / 0.1 / 0.05  - подвести на столько мм"
echo "            -2                  - ОТВЕСТИ на 2мм назад"
echo "            g                   - весы показали вес, идём калибровать"
echo "            q                   - отменить всё"
echo ""
while true; do
    printf "  Z=%s | шаг (мм) / g / q: " "$(zpos)"
    read -r STEP </dev/tty
    case "$STEP" in
        q|Q) q "ABORT"; echo "  отменено"; exit 0 ;;
        g|G) break ;;
        "") continue ;;
        -*) D=${STEP#-}; q "ZDN D=$D
M400" ;;
        *)  q "ZUP D=$STEP
M400" ;;
    esac
done

# ---------- шаг 5: CALIBRATE ----------------------------------------------------
echo ""
echo "=============================================="
echo " [5] Ввод показания весов"
echo "=============================================="
echo "  ⚠️ НУЖНО НЕ МЕНЕЕ 460 г на весах."
echo "     Формально Klipper требует минимум 50 г, но есть второе условие:"
echo "     разница с TARE должна быть >1% сигнала - а на Q2 это набирается"
echo "     только к ~460 г. При меньшем весе команда откажет."
echo "     Поэтому и весы нужны с пределом от 500 г."
echo ""
while true; do
    ask "  Сколько граммов показывают весы ПРЯМО СЕЙЧАС? "
    GRAMS="$REPLY"
    case "$GRAMS" in
        ''|*[!0-9.]*) echo "  введите число, например 470"; continue ;;
    esac
    # Отсекаем заведомо недостаточный вес до отправки команды: на Q2 порог
    # ">1% от TARE" набирается примерно к 460 г.
    if [ "$(python3 -c "print(1 if float('$GRAMS') < 460 else 0)")" = "1" ]; then
        echo "  !! ${GRAMS}г мало - на Q2 нужно от 460 г, иначе Klipper откажет."
        printf "  подвести стол ещё на 0.05мм? [y/N]: "; read -r a </dev/tty
        [ "$a" = "y" ] && q "ZUP D=0.05
M400"
        continue
    fi
    q "CALIBRATE GRAMS=$GRAMS"; sleep 4
    RES=$(grep -iE "Counts/gram|ERROR" "$HOME/printer_data/logs/klippy.log" | tail -1)
    echo "  $RES"
    case "$RES" in
        *ERROR*)
            echo "  !! не принято. Подведите стол ещё немного (ZUP) и введите новое показание."
            printf "  подвести на 0.05мм? [y/N]: "; read -r a </dev/tty
            [ "$a" = "y" ] && q "ZUP D=0.05
M400"
            continue ;;
        *) break ;;
    esac
done

# ---------- шаг 6: ACCEPT + отвод + SAVE ----------------------------------------
echo ""
echo "=============================================="
echo " [6] Сохранение"
echo "=============================================="
q "ACCEPT"; sleep 3
grep -iE "counts_per_gram|reference_tare" "$HOME/printer_data/logs/klippy.log" | tail -2 | sed 's/^/  /'

echo "  отвожу стол от весов на 15мм (ДО SAVE_CONFIG - он перезапустит Klipper)..."
q "ZDN D=15
M400"
echo "  Z=$(zpos) - можно убирать весы"

# ★ AUTOSAVE-БЛОК ОБЯЗАН БЫТЬ ПОСЛЕДНИМ В printer.cfg.
# Если ниже "#*# <--- SAVE_CONFIG --->" есть обычная секция (например
# [load_cell_probe], дописанная сборщиком конфига в конец файла), Klipper
# откажется сохранять:
#   "Existing config autosave is corrupted. Can't complete SAVE_CONFIG"
# Калибровка тогда останется только в памяти и пропадёт при перезагрузке.
# Поэтому чиним порядок ДО сохранения.
python3 - <<'PYEOF'
import os, re
p = os.path.expanduser("~/printer_data/config/printer.cfg")
s = open(p, encoding="utf-8").read()
m = re.search(r"^#\*# <-+ SAVE_CONFIG -+>", s, flags=re.M)
if m:
    head, tail = s[:m.start()], s[m.start():]
    auto, stray = [], []
    for line in tail.splitlines(True):
        (auto if (line.startswith("#*#") or not line.strip()) else stray).append(line)
    if stray:
        open(p, "w", encoding="utf-8").write(
            head.rstrip() + "\n\n" + "".join(stray).strip("\n") + "\n\n"
            + "".join(auto).strip("\n") + "\n")
        print("  autosave-блок перенесён в конец (%d строк подняты выше)" % len(stray))
PYEOF

echo "  сохраняю (SAVE_CONFIG перезапустит Klipper)..."
q "SAVE_CONFIG"
printf "  жду Klipper"
sleep 10
for i in $(seq 1 40); do
    if [ "$(state)" = "ready" ]; then printf " ready\n"; break; fi
    printf "."; sleep 5
done

echo ""
echo "=== ИТОГ ==="
grep -E "^counts_per_gram|^reference_tare_counts|^#\*# counts_per_gram|^#\*# reference_tare" \
     "$CFG/printer.cfg" | tail -2 | sed 's/^/  /'
echo "  $(lc)"

# Проверяем, что значения РЕАЛЬНО легли на диск, а не только в память.
# Без этого калибровка пропадёт при следующей перезагрузке, и человек
# узнает об этом в самый неподходящий момент.
if grep -qE "^counts_per_gram|^#\*# counts_per_gram" "$CFG/printer.cfg"; then
    echo "  ✅ калибровка записана в printer.cfg - переживёт перезагрузку"
else
    echo ""
    echo "  ⚠️ ВНИМАНИЕ: в printer.cfg значений НЕТ - SAVE_CONFIG не сработал."
    echo "     Калибровка сейчас живёт только в памяти и пропадёт при рестарте."
    CPG=$(curl -s "$API/printer/objects/query?load_cell_probe" | python3 -c "
import sys,json
d=json.load(sys.stdin)['result']['status']['load_cell_probe']
print('%s %s' % (d.get('counts_per_gram'), d.get('reference_tare_counts')))" 2>/dev/null)
    echo "     Впишите руками в секцию [load_cell_probe] файла printer.cfg:"
    echo "       counts_per_gram: $(echo "$CPG" | cut -d' ' -f1)"
    echo "       reference_tare_counts: $(echo "$CPG" | cut -d' ' -f2)"
fi
echo ""
echo "  Если замеры нестабильны, проверьте показания весов и положение сопла."
echo ""
echo "  ДАЛЬШЕ: Z-хоминг по тензе теперь безопасен (G28 Z),"
echo "  затем Z_TILT_ADJUST и карта стола BED_MESH_CALIBRATE."
