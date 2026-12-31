#!/bin/bash
# =============================================================================
#  mmu_calibrate_all.sh - ПОЛНЫЙ цикл калибровки бокса QIDI Q2 (Happy Hare)
#  Интерактивный: ведёт по шагам, ждёт ваших замеров.
#
#  ПРАВИЛО: калибровка идёт ТОЛЬКО на пустом боксе. Если филамент найден,
#  скрипт выгружает его сам (2000мм одним заходом). Если пруток дошёл до головы -
#  сначала прогоните ./mmu_unload_all.sh, он отрежет его резаком и вытянет.
#
#  ПРИНЦИП: у каждого бокс свой - калибруем с нуля, старые числа только для СВЕРКИ.
#  Эталоны реального Q2 (для СВЕРКИ, не для подстановки!):
#    gear   -> замер ~100мм на 100мм команды (rotation_distance ~13.6)
#    bowden -> 763-782мм. Разброс между сборками ~18мм - это НОРМА (другая
#              трубка/посадка). Два независимых прогона на одной сборке дали
#              763.9 и 763.4 -> повторяемость 0.5мм, вот это и есть критерий.
#
#  ЗАПУСК:  ./mmu_calibrate_all.sh
# =============================================================================
set -u
API="http://localhost:7125"

# Отправить g-code. Если в конце строки стоит M400, curl вернётся только когда
# движение реально закончится - поэтому таймаут щедрый (движения бывают долгими:
# откат 2000мм, хоуминг). Без --max-time curl ждал бы вечно при зависании.
q() {
    local s
    s=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")
    curl -s --max-time 300 -X POST "$API/printer/gcode/script?script=$s" >/dev/null
}

# ★ ИМЕНА ДАТЧИКОВ В HH v4 ОТЛИЧАЮТСЯ ОТ v3 (сверено с железом 2026-09-07,
#   /printer/objects/list):
#     v3 mmu_pre_gate_N   -> v4 mmu_entry_N
#     v3 mmu_gate_sensor  -> v4 box0:mmu_shared_exit   (датчик хаба)
#     v3 extruder_sensor  -> v4 default:extruder        (датчик головы)
#   Со старыми именами запрос возвращает '?' и калибровка "не видит" пруток.
sens() {
    curl -s "$API/printer/objects/query?filament_switch_sensor%20$1" | python3 -c "
import sys, json
try:
    print(json.load(sys.stdin)['result']['status']['filament_switch_sensor $1'].get('filament_detected'))
except Exception:
    print('?')"
}

state() {
    curl -s "$API/printer/info" | python3 -c "import sys,json;print(json.load(sys.stdin)['result']['state'])"
}

show() {
    printf "    гейты: 0=%s 1=%s 2=%s 3=%s | хаб=%s | голова=%s\n" \
        "$(sens mmu_entry_0)" "$(sens mmu_entry_1)" \
        "$(sens mmu_entry_2)" "$(sens mmu_entry_3)" \
        "$(sens "box0:mmu_shared_exit")" "$(sens "default:extruder")"
}

homed() {
    curl -s "$API/printer/objects/query?toolhead" | python3 -c "
import sys, json
try: print(json.load(sys.stdin)['result']['status']['toolhead'].get('homed_axes') or 'нет')
except Exception: print('?')"
}

# ★ HH v4 (сверено с железом 2026-09-07):
#   - калибровки лежат в mmu/mmu_vars.cfg (свой [save_variables] у HH),
#     а НЕ в общем saved_variables.cfg, как было в v3;
#   - переменная боудена переименована:
#         v3 mmu_calibration_bowden_lengths -> v4 mmu_bowden_lengths
#   Со старым путём/именем showvars молча печатал пустоту, и результат
#   калибровки выглядел как "ничего не сохранилось".
# Выбираем ТОТ файл, где реально живёт mmu__revision: при коллизии
# [save_variables] (стоковый printer.cfg + блок HH) install-all отключает блок HH,
# и калибровки уходят в общий saved_variables.cfg. Пустой mmu_vars.cfg при этом
# может существовать как артефакт - проверяем по содержимому, а не по наличию.
VARS="$HOME/printer_data/config/mmu/mmu_vars.cfg"
grep -q 'mmu__revision' "$VARS" 2>/dev/null || VARS="$HOME/printer_data/config/saved_variables.cfg"
showvars() { grep -E "mmu_gear_rotation_distances|mmu_bowden_lengths|mmu_bowden_home" "$VARS" | sed 's/^/    /'; }

echo "=============================================="
echo " ПОЛНАЯ КАЛИБРОВКА БОКСА Q2 (Happy Hare)"
echo "=============================================="
show

# ---------- ШАГ 0: подготовка ------------------------------------------------
# Калибровка идёт всегда с нуля: сбрасываем прежние значения и очищаем тракт.
# Вопросов не задаём - это единственный осмысленный сценарий.
echo ""
echo "[0] Подготовка: очистка тракта и сброс прежних калибровок"

# ★ Если пруток ДОШЁЛ ДО ГОЛОВЫ - сначала режем, иначе откат назад упрётся
#   в лезвие резака и пруток застрянет.
if [ "$(sens "default:extruder")" = "True" ] || [ "$(sens "box0:mmu_shared_exit")" = "True" ]; then
    echo "    пруток в голове - режу штатным резаком"

    # Резаку нужны отхоумленные оси: голова едет в угол и давит на штифт.
    #
    # ★ Хомим ВСЕГДА, проверку homed_axes НЕ используем:
    #   SET_KINEMATIC_POSITION ставит флаг set_homed=xyz, хотя моторы никуда
    #   не ездили. Klipper после этого считает оси "отхоумленными" и разрешает
    #   движения - от НЕВЕРНОЙ точки отсчёта. Проверка "$(homed)" != "xyz"
    #   видит поддельный флаг и молча пропускает настоящий хоуминг.
    if true; then
        echo "    хомлю XY (sensorless; Z объявляем без PROBE - тенза может быть не калибрована)"
        # Z объявляем известным БЕЗ PROBE: G28 Z пошёл бы тензой, а она может быть
        # не калибрована -> сопло воткнётся в стол. У Q2 нет физического концевика Z.
        q "SET_KINEMATIC_POSITION X=135 Y=135 Z=120"; sleep 3

        # ★ ОБЯЗАТЕЛЬНО опустить стол ПЕРЕД хомингом XY, иначе голова поедет
        #   в угол над близким столом. Пишем ПРЯМОЙ g-code, а не макрос ZDN:
        #   макросов ZUP/ZDN может не быть (их создаёт calibrate_loadcell.sh).
        #   Знаки на Q2: +Z = стол ВНИЗ (от сопла), -Z = стол ВВЕРХ (к соплу).
        printf "        опускаю стол на 50мм ... "
        q "G91
G1 Z50 F600
G90
M400"
        printf "ok\n"

        # Хомим Y -> X -> Y (порядок из штатного _HOME_XY принтера).
        #
        # ★ Ждём ЧЕРЕЗ M400, а не фиксированной паузой: реальный хоуминг оси
        #   занимает 5-15с, а не 48с. M400 не возвращает управление, пока
        #   очередь движений не опустеет - то есть выходит ровно по факту.
        #   (idle_timeout для этого НЕ годится: он показывает "Printing"
        #    даже в полном покое.)
        for ax in Y X Y; do
            printf "        G28 %s ... " "$ax"
            # оба в одном запросе: curl вернётся, когда движение завершится
            q "G28 $ax
M400"
            printf "ok\n"
        done
        echo "        homed: $(homed)"
    fi

    # Зовём только _CUT_TIP_DO_CUT_MOTION, а не _MMU_CUT_TIP целиком: последний
    # делает движения экструдера (G1 E-80), которые Klipper блокирует ниже
    # min_extrude_temp -> "Extrude below minimum temp". Греть сопло не нужно.
    # RIP_LENGTH=0 глушит единственное движение экструдера внутри.
    PINX=$(grep -E "^variable_pin_loc_xy" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/[;#].*//' | cut -d, -f1 | tr -d ' 	')
    PINY=$(grep -E "^variable_pin_loc_xy" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/[;#].*//' | cut -d, -f2 | tr -d ' 	')
    PARKD=$(grep -E "^variable_pin_park_dist" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/[;#].*//' | tr -d ' 	')
    PARKX=$(python3 -c "print(${PINX:-15} + ${PARKD:-5})")
    printf "        режу ... "
    q "_CUT_TIP_DO_CUT_MOTION PIN_PARK_X_LOC=$PARKX PIN_PARK_Y_LOC=$PINY RIP_LENGTH=0
M400"
    printf "ok\n"
    show
fi

# ВАЖНО: ВЫГРУЗИТЬ ДО СБРОСА. После сброса MMU_EJECT/MMU_UNLOAD откажут
# ("Calibration steps are not complete") и пруток застрянет в гейте.
# Прямой MMU_TEST_MOVE калибровок НЕ требует и работает всегда.
for g in 0 1 2 3; do
    [ "$(sens mmu_entry_$g)" = "True" ] || continue
    printf "    гейт %s заряжен - выгружаю 2000мм одним заходом ... " "$g"
    q "MMU_SELECT GATE=$g"; sleep 3
    q "MMU_TEST_MOVE MOVE=-2000 SPEED=120
M400"
    printf "ok\n"
    if [ "$(sens mmu_entry_$g)" = "True" ]; then
        echo "    !! гейт $g не освободился - вытащите пруток вручную и запустите заново"
        exit 1
    fi
done
show

echo "    сбрасываю прежние калибровки"
q "MMU_CALIBRATE_GEAR RESET=1";   sleep 3
q "MMU_CALIBRATE_BOWDEN RESET=1"; sleep 3
# РЕСТАРТ ОБЯЗАТЕЛЕН: RESET пишет только saved_variables.cfg, а живой объект
# mmu в памяти продолжает работать со СТАРЫМ rotation_distance -> филамент
# по-прежнему грузится до хаба. Признак применения: gate_status [-1,-1,-1,-1].
#
# ⚠️ THR (голова на GPIO-UART) часто не отвечает с ПЕРВОГО раза:
#    "mcu 'THR': Unable to connect" / "Serial connection closed" на identify.
#    Это капризный handshake, а НЕ поломка - голова при этом жива.
#    Лечится повторным рестартом, поэтому делаем до 3 попыток.
echo "    рестарт Klipper (без него сброс НЕ применится)..."
KOK=0
for n in 1 2 3; do
    [ $n -gt 1 ] && echo "    попытка $n из 3 (THR не ответил - это норма)"
    sudo systemctl restart klipper
    sleep 10
    printf "    жду"
    for i in $(seq 1 24); do
        if [ "$(state)" = "ready" ]; then printf " ready\n"; KOK=1; break; fi
        printf "."
        sleep 5
    done
    [ $KOK = 1 ] && break
    printf " не поднялся\n"
done
if [ $KOK = 0 ]; then
    echo "    !! Klipper не поднялся за 3 попытки."
    echo "       Проверьте: sudo systemctl restart klipper"
    echo "       Голова жива? timeout 15 ~/klippy-env/bin/python ~/klipper/klippy/console.py -b 500000 /dev/ttyAMA0 </dev/null | grep Loaded"
    exit 1
fi
echo "    state: $(state)"
showvars

# ---------- ШАГ 1: калибровка GEAR ----------------------------------------
echo ""
echo "=============================================="
echo " [1] КАЛИБРОВКА GEAR (rotation_distance)"
echo "=============================================="
echo "Сам бокс занимает ~250-300мм - пруток вылезет наружу только после этого."
echo ""
echo "  >> Для ЭТОГО шага PTFE-трубку бокс->голова нужно СНЯТЬ:"
echo "     пруток должен выйти наружу, чтобы его можно было отрезать и замерить."
echo "     Перед шагом [2] скрипт напомнит надеть её обратно."
echo ""
# ★ Гейт НЕ хардкодим: датчики pre_gate_0..3 индивидуальны, поэтому скрипт
#   сам видит, куда вы реально вставили пруток. Иначе при зарядке, скажем,
#   гейта 2 крутился бы пустой мотор гейта 0.
echo "  1) Вставьте пруток в ЛЮБОЙ гейт до срабатывания датчика."
echo "     Скрипт сам определит, в какой именно."
CAL_GATE=""
while true; do
    printf "     Пруток вставлен? (y/n): "
    read -r YN </dev/tty
    case "$YN" in
        n|N) echo "     Прервано. Вставьте пруток и запустите скрипт заново."; exit 0 ;;
        y|Y) ;;
        *)   echo "     введите y или n"; continue ;;
    esac

    # ищем заряженные гейты
    FOUND=""
    for g in 0 1 2 3; do
        [ "$(sens mmu_entry_$g)" = "True" ] && FOUND="$FOUND $g"
    done
    set -- $FOUND
    case $# in
        0) echo "     !! ни один датчик не сработал - вставьте пруток глубже, до упора в шестерню"
           continue ;;
        1) CAL_GATE="$1"
           echo "     обнаружен филамент в ГЕЙТЕ $CAL_GATE"
           # ★ Happy Hare требует для gear-калибровки именно ГЕЙТ 0:
           #   в mmu_calibration_manager.py - "Initial calibration on gate 0
           #   also sets all gates as auto calibration starting point".
           #   С другого гейта команда откажет.
           if [ "$CAL_GATE" != "0" ]; then
               echo ""
               echo "     !! Happy Hare калибрует gear ТОЛЬКО по ГЕЙТУ 0"
               echo "     !! (он задаёт базу rotation_distance для всех остальных)."
               echo "     !! Переставьте пруток в гейт 0 и ответьте y заново."
               echo ""
               continue
           fi ;;
        *) echo "     !! филамент сразу в нескольких гейтах:$FOUND"
           echo "     !! для калибровки нужен РОВНО ОДИН - уберите лишние"
           continue ;;
    esac

    # Пауза перед подачей: успеть убрать руки от механизма
    printf "     старт через 5"
    for s in 4 3 2 1; do sleep 1; printf " %d" "$s"; done
    sleep 1; printf " ПОЕХАЛИ\n"
    break
done
show

echo "  2) Проталкиваю 350мм сквозь бокс (гейт $CAL_GATE)..."
q "MMU_SELECT GATE=$CAL_GATE"; sleep 3
q "MMU_TEST_MOVE MOVE=350 SPEED=40
M400"

printf '  3) ОТРЕЖЬ торчащий кончик ЗАПОДЛИЦО (это нулевая отметка). Enter: '
read -r _ </dev/tty

echo "  4) Подаю контрольные 100мм..."
q "MMU_TEST_MOVE MOVE=100 SPEED=25
M400"

printf '  5) Измерь ЛИНЕЙКОЙ вылезший отрезок и введи мм (эталон ~100.16): '
read -r MEAS </dev/tty
q "MMU_CALIBRATE_GEAR LENGTH=100 MEASURED=$MEAS SAVE=1"; sleep 5
showvars

# ---------- ШАГ 2: калибровка BOWDEN --------------------------------------
echo ""
echo "=============================================="
echo " [2] КАЛИБРОВКА BOWDEN (длина трубки)"
echo "=============================================="
echo ""
echo "  ##########################################################"
echo "  #  !!! НАДЕНЬ ОБРАТНО PTFE-ТРУБКУ !!!                    #"
echo "  #                                                        #"
echo "  #  Для калибровки GEAR трубку снимали (нужен был доступ  #"
echo "  #  к прутку для замера). Для калибровки ХАБА и BOWDEN    #"
echo "  #  она ОБЯЗАТЕЛЬНА - без неё пруток не дойдёт до         #"
echo "  #  экструдера и калибровка вернёт 0.0мм либо промах.     #"
echo "  #                                                        #"
echo "  #  Проверь: трубка бокс->голова НАДЕТА и ЗАЩЁЛКНУТА      #"
echo "  #  с ОБЕИХ сторон (в боксе и в голове).                  #"
echo "  ##########################################################"
echo ""
printf '  Трубка надета и защёлкнута с обеих сторон? (y/N): '
read -r TUBE </dev/tty
if [ "$TUBE" != "y" ]; then
    echo "  Прервано. Надень трубку и запусти скрипт заново."
    echo "  (калибровка GEAR уже сохранена - на шаге 0 отвечай N)"
    exit 1
fi
echo "  ! стартовое состояние: пруток в гейте, ЗА ХАБОМ ПУСТО (gate_sensor=False)"
show
if [ "$(sens "box0:mmu_shared_exit")" = "True" ]; then
    echo "  !! за хабом филамент - отвожу назад"
    for i in 1 2 3 4 5 6 7 8; do
        q "MMU_TEST_MOVE MOVE=-40 SPEED=25
M400"
        if [ "$(sens "box0:mmu_shared_exit")" = "False" ]; then break; fi
    done
    show
fi
printf '  Enter для запуска калибровки bowden (~2 мин, ничего не трогай): '
read -r _ </dev/tty
# ============================================================================
#  !!! ЗАПУСКАТЬ БЕЗ ПАРАМЕТРОВ (Method A) !!!
#  MMU_CALIBRATE_BOWDEN сам делает preload, парковку в гейте и гонит пруток
#  до экструдера (extruder_homing_endstop: extruder). Точная стартовая позиция
#  ему НЕ нужна - он отталкивается от датчика mmu_gate.
#
#  НЕ добавлять MANUAL=1 - это ДРУГОЙ метод (ручной ввод длины оператором).
#  С ним калибровка возвращает "Filament homed back to gate after 0.0mm" и
#  сохраняет 0.0mm - проверено, так терялось время.
#  REPEATS тоже не нужен: метод A меряет за один проход.
# ============================================================================
q "MMU_CALIBRATE_BOWDEN
M400"
grep -iE "bowden|Calibrat" "$HOME/printer_data/logs/klippy.log" | tail -6 | sed 's/^/    /'
showvars

# Примечание: дистанция выброса из бокса (gate_final_eject_distance) и лимиты
# gate_homing_max НЕ спрашиваются здесь - они уже прописаны рабочими значениями
# (1500) в install-all.sh из проверенного референса bb_ref. Автозахват и выброс
# работают через homing со стопом по датчику, ручной ввод не нужен.

# ⚠️ ФИНАЛЬНЫЙ РЕСТАРТ ОБЯЗАТЕЛЕН (найдено вживую 2026-08-25).
# Happy Hare пишет калибровки в saved_variables.cfg, но в ПАМЯТИ держит старые значения
# до перезапуска: MMU_STATUS показывал bowden = -1.0, хотя в файле уже лежало 760.9,
# и HH ругался "Calibration steps are not complete". Рестарт на ШАГЕ 0 (перед калибровкой)
# этого НЕ закрывает — нужен ещё и после записи.
echo ""
echo "    применяю калибровки (рестарт Klipper)..."
KOK=0
for n in 1 2 3; do
    [ $n -gt 1 ] && echo "    попытка $n из 3 (THR не ответил - это норма)"
    sudo systemctl restart klipper
    sleep 10
    printf "    жду"
    for i in $(seq 1 24); do
        if [ "$(state)" = "ready" ]; then printf " ready\n"; KOK=1; break; fi
        printf "."
        sleep 5
    done
    [ $KOK = 1 ] && break
    printf " не поднялся\n"
done
[ $KOK = 0 ] && echo "    !! Klipper не поднялся - калибровки в файле ЕСТЬ, примените вручную: sudo systemctl restart klipper"

echo ""
echo "=== ИТОГ ==="
showvars
