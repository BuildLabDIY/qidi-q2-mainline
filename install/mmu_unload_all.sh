#!/bin/bash
# =============================================================================
#  mmu_unload_all.sh - выгрузить ВСЕ катушки из бокса QIDI Q2 (Happy Hare)
#
#  ЗАПУСК:  ./mmu_unload_all.sh
#
#  Аргументы НЕ нужны: скрипт сам находит заряженный гейт, сам режет пруток
#  штатным резаком головы и сам всё выгружает.
#
#  ★ ГРЕТЬ СОПЛО НЕ НУЖНО - пруток отрезается лезвием и вытягивается механически.
#
#  ★ РАБОТАЕТ БЕЗ КАЛИБРОВОК. Если gear/bowden сброшены, Happy Hare отказывается
#    двигать филамент (MMU_EJECT/MMU_UNLOAD -> "Calibration steps are not
#    complete"). Поэтому всё делается прямым MMU_TEST_MOVE, которому калибровки
#    не требуются.
# =============================================================================
set -u
API="http://localhost:7125"

q() {
    local s
    s=$(python3 -c "import urllib.parse,sys;print(urllib.parse.quote(sys.argv[1]))" "$1")
    curl -s -X POST "$API/printer/gcode/script?script=$s" >/dev/null
}
# ★ ИМЕНА ДАТЧИКОВ В HH v4 ОТЛИЧАЮТСЯ ОТ v3 (сверено с железом 2026-09-07):
#     v3 mmu_pre_gate_N   -> v4 mmu_entry_N
#     v3 mmu_gate_sensor  -> v4 box0:mmu_shared_exit   (датчик хаба)
#     v3 extruder_sensor  -> v4 default:extruder        (датчик головы)
#   Со старыми именами запрос возвращает '?' и скрипт "не видит" пруток.
sens() {
    curl -s "$API/printer/objects/query?filament_switch_sensor%20$1" | python3 -c "
import sys, json
try: print(json.load(sys.stdin)['result']['status']['filament_switch_sensor $1'].get('filament_detected'))
except Exception: print('?')"
}
state() { curl -s "$API/printer/info" | python3 -c "import sys,json;print(json.load(sys.stdin)['result']['state'])" 2>/dev/null; }
homed() { curl -s "$API/printer/objects/query?toolhead" | python3 -c "
import sys,json
try: print(json.load(sys.stdin)['result']['status']['toolhead'].get('homed_axes') or 'нет')
except Exception: print('?')"; }
show() {
    printf "    гейты: 0=%s 1=%s 2=%s 3=%s | хаб=%s | голова=%s\n" \
        "$(sens mmu_entry_0)" "$(sens mmu_entry_1)" \
        "$(sens mmu_entry_2)" "$(sens mmu_entry_3)" \
        "$(sens "box0:mmu_shared_exit")" "$(sens "default:extruder")"
}

echo "=============================================="
echo " ВЫГРУЗКА ВСЕГО БОКСА Q2"
echo "=============================================="
[ "$(state)" = "ready" ] || { echo "!! Klipper не ready (сейчас: $(state))"; exit 1; }
show

# ---------------------------------------------------------------------------
# 1. Филамент в голове? Тогда режем его штатным резаком.
# ---------------------------------------------------------------------------
if [ "$(sens "default:extruder")" = "True" ] || [ "$(sens "box0:mmu_shared_exit")" = "True" ]; then
    echo ""
    echo "  Ну что ж ты за человек - опять пруток в голове оставил."
    echo "  Ладно, режу сам."
    echo ""

    # Резак механический: голова едет в угол и давит на штифт-толкатель.
    # Координаты уже прописаны в mmu_macro_vars.cfg:
    #   variable_pin_loc_xy            : 15, 0.5   (позиция штифта)
    #   variable_pin_loc_compressed_xy : -0.5, 0.5 (полностью нажат)
    #   variable_blade_pos             : 55        (сопло -> лезвие, мм)
    # Поэтому НЕ вбиваем свои координаты, а зовём штатный _MMU_CUT_TIP -
    # он знает и позиции, и ток моторов на резку, и скорости.
    #
    # Резаку нужны отхоумленные оси: без этого он промахнётся мимо штифта.
    #
    # ★ Хомим ВСЕГДА, проверку homed_axes НЕ используем:
    #   SET_KINEMATIC_POSITION ставит флаг set_homed=xyz, хотя моторы никуда
    #   не ездили. Klipper после этого считает оси "отхоумленными" и разрешает
    #   движения - от НЕВЕРНОЙ точки отсчёта. Проверка "$(homed)" != "xyz"
    #   видит поддельный флаг и молча пропускает настоящий хоуминг.
    if true; then
        echo "  [1/3] Хомлю XY (sensorless, тензу не трогаем)"
        # Z объявляем известным БЕЗ PROBE: тенза может быть не калибрована,
        # и G28 Z воткнул бы сопло в стол.
        q "SET_KINEMATIC_POSITION X=135 Y=135 Z=120"; sleep 3
        # ★ ОБЯЗАТЕЛЬНО опустить стол ПЕРЕД хомингом XY, иначе голова поедет
        #   в угол над близким столом. Пишем ПРЯМОЙ g-code, а не макрос ZDN:
        #   макросов ZUP/ZDN может не быть (их создаёт calibrate_loadcell.sh).
        #   Знаки на Q2: +Z = стол ВНИЗ (от сопла), -Z = стол ВВЕРХ (к соплу).
        echo "        опускаю стол на 50мм"
        q "G91"; sleep 1
        q "G1 Z50 F600"; sleep 1
        q "G90"; sleep 20
        for ax in Y X Y; do
            printf "        G28 %s" "$ax"
            q "G28 $ax"
            for i in $(seq 1 24); do
                printf "."
                sleep 2
                [ "$(homed)" != "нет" ] && break
            done
            printf "\n"
        done
        q "SET_KINEMATIC_POSITION Z=120"; sleep 2
        echo "        homed: $(homed)"
    fi

    echo "  [2/3] Режу пруток штатным резаком"
    # ★ ПОЧЕМУ НЕ _MMU_CUT_TIP ЦЕЛИКОМ:
    #   Он до и после резки делает движения экструдера (G1 E-80 и др.), а Klipper
    #   блокирует их ниже min_extrude_temp (170°C) -> "Extrude below minimum temp".
    #   Греть сопло ради выгрузки не нужно и вредно (лишний нагрев + сопли).
    #   Сама резка - это движение ГОЛОВЫ к штифту-толкателю, экструдер в ней не
    #   участвует. Поэтому зовём только _CUT_TIP_DO_CUT_MOTION и глушим
    #   единственное движение экструдера внутри через RIP_LENGTH=0.
    #
    #   Координаты берём из вашего mmu_macro_vars.cfg (variable_pin_loc_xy и
    #   variable_pin_park_dist), а не хардкодим - при смене конфига они разъедутся.
    PINX=$(grep -E "^variable_pin_loc_xy" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/;.*//' | cut -d, -f1 | tr -d ' ')
    PINY=$(grep -E "^variable_pin_loc_xy" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/;.*//' | cut -d, -f2 | tr -d ' ')
    PARKD=$(grep -E "^variable_pin_park_dist" ~/printer_data/config/mmu/base/mmu_macro_vars.cfg \
           | sed 's/.*: *//; s/;.*//' | tr -d ' ')
    PARKX=$(python3 -c "print(${PINX:-15} + ${PARKD:-5})")
    echo "        штифт X=$PINX Y=$PINY, парковка X=$PARKX"
    q "_CUT_TIP_DO_CUT_MOTION PIN_PARK_X_LOC=$PARKX PIN_PARK_Y_LOC=$PINY RIP_LENGTH=0"
    for i in $(seq 1 25); do printf "."; sleep 2; done
    printf "\n"
    show
fi

# ---------------------------------------------------------------------------
# 2. Найти заряженный гейт: крутим каждый мотор и смотрим, где шевелится.
#    Датчики mmu_gate/extruder ОБЩИЕ на все гейты, поэтому источник
#    определяется только так - подачей от каждого гейта по очереди.
# ---------------------------------------------------------------------------
echo ""
echo "  [3/3] Ищу заряженные гейты и выгружаю"
UNLOADED=0
for g in 0 1 2 3; do
    [ "$(sens mmu_entry_$g)" = "True" ] || continue

    echo ""
    echo "    --- гейт $g: филамент есть, выгружаю ---"
    q "MMU_SELECT GATE=$g"; sleep 4

    # 2000мм ОДНИМ ЗАХОДОМ, а не частями: дробление на проходы по 500мм
    # заставляет мотор останавливаться и снова захватывать пруток, а на
    # длинном тракте (бокс ~250-300мм + боуден ~763мм + хвост) это лишний
    # риск проскальзывания. Один непрерывный откат надёжнее.
    printf "        откат 2000мм одним заходом"
    q "MMU_TEST_MOVE MOVE=-2000 SPEED=120"
    # 2000мм на 120мм/с ≈ 17с, берём с запасом
    for i in $(seq 1 30); do printf "."; sleep 2; done
    printf "\n"
    if [ "$(sens mmu_entry_$g)" = "False" ]; then
        echo "        гейт $g ПУСТ"
        UNLOADED=$((UNLOADED+1))
    else
        echo "        !! гейт $g всё ещё занят - вытащите вручную"
    fi
done

echo ""
echo "=============================================="
echo " ИТОГ"
echo "=============================================="
show
BAD=""
for g in 0 1 2 3; do [ "$(sens mmu_entry_$g)" = "True" ] && BAD="$BAD $g"; done
[ "$(sens "box0:mmu_shared_exit")" = "True" ] && BAD="$BAD хаб"
[ "$(sens "default:extruder")" = "True" ] && BAD="$BAD голова"

if [ -z "$BAD" ]; then
    echo "  ✅ БОКС ПУСТ - можно запускать ./mmu_calibrate_all.sh"
else
    echo "  ⚠️ остался филамент:$BAD"
    echo "     вытащите вручную и запустите скрипт ещё раз"
fi
