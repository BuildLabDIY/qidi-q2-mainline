#!/bin/bash
# =============================================================================
#  box_toggle.sh - включить/выключить бокс (Happy Hare) без переустановки
#
#  Happy Hare (апстрим moggieuk) ставится ВСЕГДА, даже если бокса нет. Этот
#  скрипт лишь подключает или отключает его секции в printer.cfg, поэтому
#  купленный позже бокс не требует проходить установку заново.
#
#  ЗАЧЕМ ЭТО ВООБЩЕ НУЖНО:
#  Klipper не умеет "необязательный" MCU - если в конфиге объявлен [mcu mmu],
#  а платы нет на шине, старт падает с "mcu 'mmu': Unable to connect".
#  Конфиг статичен, поэтому подключение бокса требует рестарта - "на лету",
#  как на стоковой прошивке QIDI, не выйдет.
#
#  ЗАПУСК:
#    box_toggle.sh on      включить бокс  (+ перезапуск Klipper)
#    box_toggle.sh off     выключить бокс (+ перезапуск Klipper)
#    box_toggle.sh auto    по факту: есть на шине -> on, нет -> off
#    box_toggle.sh status  показать текущее состояние, ничего не менять
#
#  Через Mainsail: Service Control -> mmu-toggle (start = on, stop = off).
# =============================================================================
set -u
CFG="$HOME/printer_data/config/printer.cfg"
# Флаг "человек решил сам": ставится при явных on/off (в т.ч. тумблером в
# Mainsail), чтобы auto при следующем старте не перебил его выбор.
MANUAL="$HOME/printer_data/.box_manual"
API="http://localhost:7125"

# Строки, которые подключают бокс. Апстрим Happy Hare пишет в printer.cfg:
#   [include mmu/base/*.cfg]                 - все конфиги бокса
#   [include mmu/optional/client_macros.cfg] - HH-версии PAUSE/RESUME/CANCEL_PRINT
# Обе включаются/выключаются вместе с боксом (чистый апстрим Happy Hare).
# (client_macros PAUSE дублирует mainsail.cfg PAUSE -> см. set_mainsail ниже:
#  бокс ВКЛ -> mainsail выкл, бокс ВЫКЛ -> mainsail вкл.)
LINES=(
    "[include mmu/base/*.cfg]"
    "[include mmu/optional/client_macros.cfg]"
    # ★ HH v4: макросы MMU лежат отдельным каталогом и тоже ссылаются на юнит.
    "[include mmu/macros/*.cfg]"
    # ★ Сушилка бокса: секции heater/fan/sensor завязаны на пины box0:*.
    #   Без бокса на шине Klipper падает на первой же из них.
    "[include q2_box_extras.cfg]"
    # ★ Кнопки выброса: [mmu_button] ссылается на юнит бокса.
    "[include mmu/mmu_eject_buttons.cfg]"
    # ★ Перехват MMU_LOAD: rename_existing НЕЛЬЗЯ обернуть в Jinja, а без
    #   бокса команды MMU_LOAD не существует -> Klipper падает на connect.
    "[include q2_mmu_load_override.cfg]"
    # ★ 2026-11-25: свои строки MMU ([mmu_unit box0] и т.п.) без бокса дают
    #   "Section 'mmu_unit box0' is not a valid config section". Файла может
    #   не быть (он личный): тогда строки в printer.cfg нет и ничего не меняется.
    "[include q2_mmu_personal.cfg]"
)

# Бокс на шине: сток QIDI_BOX_V2_* ИЛИ mainline stm32f401xc_* (после прошивки).
# ВАЖНО: `ls a b` при несуществующем b возвращает код ≠0, ДАЖЕ если a найден -
# нельзя проверять по exit code ls с двумя путями. Ищем первый совпавший путь.
box_find() {
    ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 2>/dev/null | head -1
    ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1
}
box_on_bus() { [ -n "$(box_find | head -1)" ]; }

# Подставить РЕАЛЬНЫЙ serial бокса (by-id) в mmu/base/mmu.cfg. В нашем шаблоне
# стоит плейсхолдер __BOX_SERIAL__ (или ранее подставленный by-id), а у реального
# бокса ID свой: сток QIDI_BOX_V2_1.1.3_640061..., mainline stm32f401xc_...
# Без верного serial Klipper падает "mcu 'mmu': Unable to open serial port".
# Берём serial из бокса, который СЕЙЧАС на шине, при первом же включении.
sync_box_serial() {
    # ★ HH v4: [mcu <unit>] и его serial живут в mmu_hardware_<unit>.cfg,
    #   а НЕ в mmu.cfg (как было в v3). Плюс v4 пишет конфиг С ВЫРАВНИВАНИЕМ
    #   ("serial                   : /dev/..."), поэтому шаблон '^serial: ' из v3
    #   не подходит — нужен '^serial[[:space:]]*:'.
    #   Ищем во всех кандидатах: сначала v4-файлы, затем v3-mmu.cfg (совместимость).
    local real found=0
    real=$(box_find | head -1)
    [ -n "$real" ] || return 0

    local f
    for f in "$HOME"/printer_data/config/mmu/base/mmu_hardware_*.cfg              "$HOME"/printer_data/config/mmu/base/mmu.cfg; do
        [ -f "$f" ] || continue
        grep -qE '^serial[[:space:]]*:' "$f" || continue
        found=1
        # ⚠️ НЕ sed: обратная ссылка (backref) в строке, проходящей через
        #    уровней кавычек, ломалась в управляющий символ и СЪЕДАЛА слово
        #    "serial" (конфиг превращался в мусор). Python надёжнее.
        # serial передаём АРГУМЕНТОМ, а не через переменную окружения:
        # так проще тестировать, и не зависим от того, как окружение
        # обрабатывает пути вида /dev/... (на MSYS/Git Bash env их конвертирует).
        python3 - "$f" "$real" <<'PYSER'
import io, os, re, sys
p, real = sys.argv[1], sys.argv[2]
s = io.open(p, encoding="utf-8").read()
NL = chr(10)
# Меняем только часть ПОСЛЕ двоеточия, выравнивание сохраняем.
# Класс "не-пробельный или не-перевод" вместо обычного пробельного:
# обычный вариант съел бы перевод строки при пустом значении.
pat = re.compile("^(serial[^" + chr(92) + "S" + chr(92) + "n]*:[^" + chr(92) + "S" + chr(92) + "n]*).*$", re.M)
new = pat.sub(lambda m: m.group(1) + real, s, count=1)
if new != s:
    io.open(p, "w", encoding="utf-8", newline=NL).write(new)
    print("  serial boksa v %s -> %s" % (os.path.basename(p), os.path.basename(real)))
PYSER
    done
    [ "$found" = 1 ] || echo "  ⚠️ строка serial не найдена ни в одном mmu-конфиге"
}

# Бокс считается включённым, если строка include НЕ закомментирована
box_enabled() {
    grep -qE '^\[include mmu/base/\*\.cfg\]' "$CFG" 2>/dev/null
}

set_box() {   # set_box on|off -> 0 если конфиг изменился
    local want="$1" changed=0
    # при включении - сперва подставить реальный serial бокса в mmu.cfg
    [ "$want" = "on" ] && sync_box_serial
    for l in "${LINES[@]}"; do
        # ★ 2026-11-25: строка может нести свой хвостовой комментарий
        #   ("[include x.cfg]   # пояснение"). Выключение сохраняет его и
        #   дописывает наш маркер, включение снимает только "#" и маркер.
        if [ "$want" = "on" ]; then
            # снять комментарий, если он есть
            if grep -qF "#$l" "$CFG"; then
                python3 - "$CFG" "$l" <<'PY'
import sys, re
p, line = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
s = re.sub(r"^#(" + re.escape(line) + r"(?:[ \t]+#.*?)?)[ \t]+# бокс выключен[ \t]*$",
           r"\1", s, flags=re.M)
# старый формат без маркера: строка целиком
s = re.sub(r"^#(" + re.escape(line) + r")[ \t]*$", r"\1", s, flags=re.M)
open(p, "w", encoding="utf-8", newline="\n").write(s)
PY
                changed=1
            fi
        else
            if grep -qE "^$(printf '%s' "$l" | sed 's/[][\.*^$/]/\\&/g')([[:space:]]+#.*|[[:space:]]*)$" "$CFG"; then
                python3 - "$CFG" "$l" <<'PY'
import sys, re
p, line = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
s = re.sub(r"^(" + re.escape(line) + r"(?:[ \t]+#.*|[ \t]*))$",
           lambda m: "#" + m.group(1).rstrip() + "   # бокс выключен",
           s, flags=re.M)
open(p, "w", encoding="utf-8", newline="\n").write(s)
PY
                changed=1
            fi
        fi
    done

    return $((1 - changed))
}

restart_klipper() {
    # FIRMWARE_RESTART, а не systemctl: после смены конфига платы могут остаться
    # в shutdown, и обычный рестарт не поднимет ("Can not update MCU 'mcu'
    # config as it is shutdown").
    curl -s -m 10 -X POST "$API/printer/firmware_restart" >/dev/null 2>&1 \
        || sudo systemctl restart klipper
    # ★ 2026-08-20: если система ВЫКЛЮЧАЕТСЯ — ждать подъёма Klipper бессмысленно,
    #   он уже не поднимется. Раньше скрипт крутил 24x5c впустую, юнит висел в
    #   stopping до TimeoutStopSec, а MCU успевали проснуться от FIRMWARE_RESTART.
    if systemctl is-system-running 2>/dev/null | grep -qE "stopping"; then
        printf "  система выключается - ожидание Klipper пропущено
"
        return 0
    fi
    printf "  жду Klipper"
    for i in $(seq 1 24); do
        s=$(curl -s -m 5 "$API/printer/info" 2>/dev/null \
            | python3 -c "import sys,json;print(json.load(sys.stdin)['result']['state'])" 2>/dev/null)
        if [ "$s" = "ready" ]; then printf " ready\n"; return 0; fi
        printf "."
        sleep 5
    done
    printf " не дождался\n"
    return 1
}

# Переключение mainsail.cfg НЕЗАВИСИМО от set_box: PAUSE/RESUME/CANCEL_PRINT
# есть и в mainsail.cfg, и в mmu/optional/client_macros.cfg -> держать оба
# нельзя ("macro PAUSE already defined"). Поэтому обратно к боксу:
#   бокс ВКЛ  -> mainsail.cfg ВЫКЛ   бокс ВЫКЛ -> mainsail.cfg ВКЛ
set_mainsail() {   # set_mainsail on|off  (on = бокс включён -> mainsail выкл)
    python3 - "$CFG" "$1" <<'PYMS'
import sys, re
p, box = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()
if box == "on":
    s = re.sub(r"^\[include mainsail\.cfg\].*$",
               "#[include mainsail.cfg]   # box on: PAUSE from client_macros",
               s, flags=re.M)
else:
    if re.search(r"^#?\[include mainsail\.cfg\]", s, flags=re.M):
        s = re.sub(r"^#?\[include mainsail\.cfg\].*$",
                   "[include mainsail.cfg]   # PAUSE/RESUME/CANCEL_PRINT (no box)",
                   s, flags=re.M)
    else:
        m = re.search(r"^\[", s, flags=re.M)
        pos = m.start() if m else 0
        s = s[:pos] + "[include mainsail.cfg]   # PAUSE/RESUME/CANCEL_PRINT (no box)\n" + s[pos:]
open(p, "w", encoding="utf-8", newline="\n").write(s)
PYMS
}

# Штатный датчик филамента QIDI [filament_switch_sensor] (пин THR:PA1).
# Тот же пин у Happy Hare как 'extruder_switch_pin' в mmu/base/mmu_hardware.cfg,
# поэтому держать оба нельзя: HH ругается "may interfere with MMU functionality",
# и датчик Klipper может поставить ложную паузу при штатной смене катушки.
# Логика обратная боксу (как у mainsail.cfg):
#   бокс ВКЛ  -> датчик выключен из Klipper (за прутком следит HH)
#   бокс ВЫКЛ -> датчик включён (за прутком следит сам Klipper: пауза при обрыве)
set_fsensor() {   # set_fsensor on|off  (on = бокс включён -> датчик выкл)
    python3 - "$CFG" "$1" <<'PYFS'
import sys, re
p, box = sys.argv[1], sys.argv[2]
s = open(p, encoding="utf-8").read()

MARK = "#FS#"   # собственный маркер: снимаем ровно то, что сами поставили

if box == "on":
    # выключить датчик: закомментировать секцию маркером
    m = re.search(r"^\[filament_switch_sensor [^\]]+\]\n(?:(?!^\[|^#FS#).*\n)*", s, flags=re.M)
    if m:
        block = m.group(0).rstrip("\n")
        out = "\n".join(MARK + l for l in block.split("\n"))
        s = s[:m.start()] + out + "\n" + s[m.end():]
        open(p, "w", encoding="utf-8", newline="\n").write(s)
else:
    # включить датчик: снять маркер
    if MARK in s:
        s = re.sub(r"^" + re.escape(MARK), "", s, flags=re.M)
        open(p, "w", encoding="utf-8", newline="\n").write(s)
PYFS
}

case "${1:-status}" in
    on)
        if box_enabled; then
            set_mainsail on
            set_fsensor on
            echo "on" > "$MANUAL"; echo "  бокс уже включён"
        else
            if ! box_on_bus; then
                # Бокса нет на шине -> НЕ включаем: иначе Klipper падает на
                # [mcu mmu] ("Unable to open serial port"), сервис -> failed,
                # и "остановить" уже нечего. Ждём физического подключения.
                # ★ 2026-10-07: mainsail.cfg и датчик филамента тоже НЕ трогаем.
                #   Раньше set_mainsail on / set_fsensor on стояли ДО этой
                #   проверки: служба включена и при каждой загрузке хоста
                #   вызывает "on" -> без бокса mainsail.cfg закомментировался,
                #   и после ближайшего рестарта Klipper пропадали
                #   PAUSE/RESUME/CANCEL_PRINT ("Missing configuration").
                echo "  !! бокса нет на шине - НЕ включаю (Klipper бы не стартовал)."
                echo "     Проверьте USB-кабель бокса и нажмите Start снова."
                exit 0
            fi
            set_mainsail on
            set_fsensor on
            set_box on
            echo "on" > "$MANUAL"
            echo "  бокс ВКЛЮЧЁН в printer.cfg"
            restart_klipper
        fi
        ;;
    off)
        # ★ 2026-10-07: если бокс уже выключен, но mainsail.cfg или датчик
        #   филамента были в "боксовом" положении, конфиг меняется -> без
        #   рестарта Klipper PAUSE/RESUME/CANCEL_PRINT так и не появятся.
        before=$(md5sum "$CFG")
        set_mainsail off
        set_fsensor off
        if box_enabled; then
            set_box off
            echo "off" > "$MANUAL"
            echo "  бокс ВЫКЛЮЧЕН в printer.cfg"
            restart_klipper
        else
            echo "off" > "$MANUAL"; echo "  бокс уже выключен"
            if [ "$before" != "$(md5sum "$CFG")" ]; then
                echo "  mainsail.cfg / датчик филамента возвращены"
                restart_klipper
            fi
        fi
        ;;
    auto)
        # Вызывается из ExecStartPre перед стартом Klipper: приводит конфиг
        # в соответствие с тем, что реально на шине. Рестарт тут НЕ нужен -
        # Klipper и так стартует следом.
        # ★ 2026-11-25: ГОНКА при рестарте. Остановка Klipper сбрасывает MCU,
        #   бокс уходит с шины и возвращается через ~1 с. 25.11 проверка в
        #   15:40:07 не увидела бокс (появился в 15:40:08) -> конфиг ушёл в
        #   «без бокса». Если в конфиге бокс включён, ждём его до 15 с и
        #   только потом решаем, что его нет.
        if box_enabled && ! box_on_bus; then
            for _ in $(seq 1 30); do
                sleep 0.5
                box_on_bus && break
            done
        fi
        if ! box_on_bus; then
            # Бокса физически нет - выбора не остаётся: с включёнными секциями
            # Klipper не стартует вовсе ("mcu 'mmu': Unable to connect").
            # Флаг снимаем: бокс отключили железно, прежнее решение неактуально.
            rm -f "$MANUAL"
            set_mainsail off
            set_fsensor off
            set_box off && echo "  бокса нет на шине -> выключен"
        elif [ -f "$MANUAL" ] && [ "$(cat "$MANUAL" 2>/dev/null)" = "off" ]; then
            # Бокс на шине есть, но человек выключил его тумблером - уважаем.
            set_mainsail off
            set_fsensor off
            set_box off && echo "  бокс есть, но выключен вручную -> оставляю выключенным"
        else
            set_mainsail on
            set_fsensor on
            set_box on && echo "  бокс найден на шине -> включён"
        fi
        exit 0
        ;;
    status)
        printf "  в printer.cfg: %s\n" "$(box_enabled && echo ВКЛЮЧЁН || echo выключен)"
        printf "  на шине:       %s\n" "$(box_on_bus && echo ЕСТЬ || echo нет)"
        printf "  датчик филам.: %s\n" "$(grep -qE '^\[filament_switch_sensor' "$CFG" && echo "ВКЛЮЧЁН (следит Klipper)" || echo "выключен (следит HH)")"
        ;;
    *)
        echo "использование: $0 {on|off|auto|status}"
        exit 1
        ;;
esac
