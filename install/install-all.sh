#!/bin/bash
# =============================================================================
#  install-all.sh - QIDI Q2 -> mainline Klipper, ВСЁ ОДНИМ ЗАХОДОМ
#
#  Прогоняет шаги 02-04 + 06 без остановок. Калибровки (тензо-проба и бокс)
#  сюда НЕ входят - там нужны замеры руками, см. 05-calibration.md.
#
#  ЧТО НУЖНО ДО ЗАПУСКА:
#    1. RPi с MainsailOS, доступ по SSH (см. 01-host-prep.md)
#    2. Папка Q2_mainline_install скопирована в ~/
#    3. Ваш стоковый printer.cfg лежит в ~/ (переименовывать не нужно)
#    4. MAIN подключён по USB, THR по UART (GPIO), BOX по USB напрямую
#
#  ЗАПУСК:   cd ~/Q2_mainline_install && ./install-all.sh
#
#  ФЛАГИ:    --reset         снести конфиги от прошлой попытки и начать заново
#                            (прошивки MCU НЕ трогает - они в самих платах)
#            --skip-flash    не трогать прошивки MCU (уже прошиты)
#            --skip-stack    не ставить Happy Hare/KlipperScreen
#            --only-config   только пересобрать printer.cfg
#            --only-flash    только пересобрать и прошить платы
#                            (нужно ПОСЛЕ обновления Klipper - см. 06-update.md)
#            --only-box      ТОЛЬКО собрать и прошить БОКС (MMU), ничего больше.
#                            Для случая "система уже на mainline, докупили бокс
#                            и он пришёл со стоковой прошивкой QIDI": платы MAIN
#                            и THR не трогаются, Klipper/HH не переустанавливаются.
#  Happy Hare ставится ВСЕГДА. Бокс включается/выключается тумблером в
#  Mainsail (Machine -> Service Control -> mmu-toggle), переустановка не нужна.
#            --no-screen     без KlipperScreen (если нет экрана)
#            --yes           не спрашивать подтверждения на старте
#
#  ПОВТОРНЫЙ ЗАПУСК после неудачи:  ./install-all.sh --reset
# =============================================================================
set -u

SKIP_FLASH=0; SKIP_STACK=0; ONLY_CONFIG=0; NO_SCREEN=0; ASSUME_YES=0; RESET_INSTALL=0
ONLY_FLASH=0; ONLY_BOX=0; WITH_BOX=1
for a in "$@"; do
    case "$a" in
        --skip-flash)  SKIP_FLASH=1 ;;
        --skip-stack)  SKIP_STACK=1 ;;
        --only-config) ONLY_CONFIG=1 ;;
        --only-flash)  ONLY_FLASH=1 ;;
        --only-box)    ONLY_BOX=1 ;;
        --no-screen)   NO_SCREEN=1 ;;
        --reset)       RESET_INSTALL=1 ;;
        --yes|-y)      ASSUME_YES=1 ;;
        *) echo "неизвестный флаг: $a"; exit 1 ;;
    esac
done

# Знаменатель у номера шага НЕ показываем: точное число шагов зависит от
# флагов и от того, что уже установлено, а ручной подсчёт при каждой правке
# скрипта расходился с реальностью ("[10/9]"). Показываем только номер и время.

KIT="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=versions.env
. "$KIT/versions.env" || exit 1
API="http://localhost:7125"
LOG="$HOME/install-all.log"
CFG="$HOME/printer_data/config"

# stdbuf -o0: ПОЛНОСТЬЮ небуферизованный вывод в tee. -oL (line-buffered) не
# годился: run_with_dots печатает точки printf "." БЕЗ перевода строки, а
# line-buffer держит незавершённую строку до \n -> точки застревали в буфере,
# терминал выглядел зависшим, нажатие клавиши флашило pty (это и был "зависон").
# -o0 сбрасывает каждый байт сразу -> одиночные точки видны в реальном времени.
exec > >(stdbuf -o0 tee -a "$LOG") 2>&1

# Нумерация шагов считается САМА: их число зависит от флагов
# (--only-flash делает 3 шага, полный прогон - 8). Раньше номер был вшит в
# текст и врал: два шага подряд назывались [2/8], а при --only-flash
# показывалось "из 8", хотя выполнялось три.
STEP_N=0
# Метка времени у каждой строки: при зависании видно, ГДЕ встало и НА СКОЛЬКО.
ts(){ date "+%H:%M:%S"; }

# Клонирование с ЖИВЫМ прогрессом (проценты + скорость).
#   git_clone_progress <url> <куда> [доп-аргументы git]
# git печатает "Receiving objects: 45% ... 2.10 MiB/s" в stderr при --progress.
# Показываем НЕ каждый тик (их сотни), а последнее состояние раз в ~1.5с -
# так чисто и в живом терминале, и в логе через tee. Видно проценты, скорость
# и что процесс идёт, а не завис.
git_clone_progress(){
    # Клон с живым индикатором роста папки (dir_monitor в фоне).
    # Старый awk-парсинг stderr не работал на mawk (MainsailOS).
    local url="$1" dest="$2"; shift 2
    printf '  [%s] cloning %s ...
' "$(date +%H:%M:%S)" "$(basename "$dest")"
    dir_monitor "$dest" "$(basename "$dest") (git clone)" & local mon=$!
    git clone -q "$@" "$url" "$dest"; local rc=$?
    kill $mon 2>/dev/null; wait $mon 2>/dev/null
    [ -e "$dest/.git" ] || return 1
    return $rc
}

# ---------------------------------------------------------------- ЯЗЫК ----
# Тексты вынесены в lang/ru.sh и lang/en.sh. Добавить язык = скопировать файл
# и перевести значения (ключи M_* НЕ менять).
# Выбор: параметр --lang=en, переменная LANG_CODE=en, либо вопрос при запуске.
LANG_CODE=""
for a in "$@"; do
    case "$a" in
        --lang=*) LANG_CODE="${a#--lang=}" ;;
        --en) LANG_CODE="en" ;;
        --ru) LANG_CODE="ru" ;;
    esac
done
[ -z "$LANG_CODE" ] && LANG_CODE="${INSTALL_LANG:-}"
if [ -z "$LANG_CODE" ]; then
    echo ""
    echo "  Language / Язык:  [1] Русский   [2] English"
    printf "  > "
    read -r _lang_pick </dev/tty || _lang_pick=1
    case "$_lang_pick" in 2|e|E|en|EN) LANG_CODE="en" ;; *) LANG_CODE="ru" ;; esac
fi
[ -f "$KIT/lang/$LANG_CODE.sh" ] || LANG_CODE="ru"
# shellcheck source=/dev/null
. "$KIT/lang/$LANG_CODE.sh"

step(){
    STEP_N=$((STEP_N+1))
    echo ""
    echo "=============================================================="
    echo " [$(ts)]  $M_STEP_WORD $STEP_N -- $*"
    echo "=============================================================="
}
# то же, но без номера (служебные блоки вроде сброса)
step_plain(){ echo ""; echo "=============================================================="; echo " $*"; echo "=============================================================="; }
info(){ echo "  [$(ts)] $*"; }
# * 2026-09-24: warn ВЫЗЫВАЛАСЬ в 5 местах, но НЕ БЫЛА ОПРЕДЕЛЕНА — в лог
#   валилось "warn: command not found", а само предупреждение ТЕРЯЛОСЬ.
#   Не всплывало раньше, потому что warn стоит только в ветках ошибок.
warn(){ echo "  [$(ts)] !! $*"; }
die(){ echo ""; echo "!! $M_ERROR $*"; echo "!! $M_LOG $LOG"; exit 1; }

# Найти by-id платы BOX на шине: сток QIDI_BOX_V2_* ИЛИ уже mainline stm32f401xc_*.
# 🚨 НЕ писать `ls A B` одним вызовом: если один из шаблонов не существует,
# ls возвращает код!=0 ДАЖЕ когда второй файл есть -> бокс ложно «не на шине»
# (баг №3, воскресал в шаге прошивки BOX). Проверять шаблоны РАЗДЕЛЬНО.
box_find(){
    local b
    b=$(ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 2>/dev/null | head -1)
    [ -z "$b" ] && b=$(ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1)
    [ -n "$b" ] && echo "$b"
}
box_on_bus(){ [ -n "$(box_find)" ]; }

# Запустить долгую команду и показывать растущие точки, пока она идёт.
# Иначе тишина по несколько минут выглядит как зависание.
#   run_with_dots "<текст>" <команда...>
run_with_dots(){
    local msg="$1"; shift
    printf "  %s" "$msg"
    ( "$@" >/tmp/rwd_out.txt 2>&1 ) &
    local pid=$! n=0
    while kill -0 $pid 2>/dev/null; do
        printf "."
        n=$((n+1))
        # каждые 60 точек переносим строку, чтобы не уезжала за край экрана
        if [ $((n % 60)) = 0 ]; then printf "\n  "; fi
        sleep 1
    done
    wait $pid; local rc=$?
    printf "$M_DONE_W"
    return $rc
}

# Фоновый индикатор для долгих сетевых операций (git clone Happy-Hare,
# KlipperScreen): раз в 10с печатает, сколько уже выкачано в целевую папку.
# Без него шаг молчит по 5-10 мин (медленный GitHub) и выглядит зависшим.
#   dir_monitor <папка> <подпись> &   MON=$!   ...   kill $MON
dir_monitor(){
    # печатает рост целевой папки раз в 10с, пока идёт клон/установка
    local dir="$1" label="$2" sz
    while true; do
        sz=$(du -sh "$dir" 2>/dev/null | cut -f1)
        printf '    [%s] %s: %s...\n' "$(date +%H:%M:%S)" "$label" "${sz:-0}"
        sleep 10
    done
}

kstate(){ curl -s "$API/printer/info" 2>/dev/null | python3 -c "import sys,json;print(json.load(sys.stdin)['result']['state'])" 2>/dev/null || echo "$M_OFFLINE"; }

wait_ready(){  # wait_ready <секунд> - ждёт готовности Klipper, показывая точки
    local t=${1:-90} i=0
    printf "$M_WAIT_KLIPPER"
    while [ $i -lt "$t" ]; do
        if [ "$(kstate)" = "ready" ]; then printf " ready\n"; return 0; fi
        printf "."
        sleep 5; i=$((i+5))
        if [ $((i % 300)) = 0 ]; then printf "\n  "; fi
    done
    printf "$M_TIMED_OUT"
    return 1
}

# Klipper + рестарты с ретраями.
# THR (голова на GPIO-UART) периодически не отвечает с первого раза:
#   "mcu 'THR': Unable to connect" / "Serial connection closed" на identify.
# Это капризный handshake, а НЕ поломка - голова при этом жива (проверяется
# через console.py). Лечится повторным рестартом, поэтому не сдаёмся после
# первой попытки.
restart_klipper_retry(){   # restart_klipper_retry <попыток> <ожидание_сек>
    local tries=${1:-3} wait_s=${2:-120} n=1
    while [ $n -le "$tries" ]; do
        [ $n -gt 1 ] && info "попытка $n из $tries (THR не ответил с первого раза - это норма)"
        # ★ РАЗБУДИТЬ ГОЛОВУ ПЕРЕД КАЖДЫМ СТАРТОМ.
        #   THR на GPIO-UART часто не отвечает Klipper'у ("mcu 'THR': Timeout on
        #   connect" / "Wait for identify_response"), пока к ней не обратились
        #   стоковой тулзой. serial_com_dict вычитывает словарь и тем самым
        #   выводит голову в отвечающее состояние. Без этого скрипт впустую
        #   перезапускал Klipper по кругу, хотя голова была жива и на mainline.
        sudo systemctl stop klipper 2>/dev/null
        sleep 2
        [ -x "$HOME/serial_com_dict" ] && sudo "$HOME/serial_com_dict" /dev/ttyAMA0 >/dev/null 2>&1
        sleep 2
        sudo systemctl restart klipper
        sleep 5
        if wait_ready "$wait_s"; then return 0; fi
        sudo systemctl stop klipper 2>/dev/null
        sleep 3
        n=$((n+1))
    done
    return 1
}

echo "############################################################"
echo "$M_HDR_ONESHOT"
echo "#  $(date)"
echo "############################################################"

# ---------------------------------------------------------------- проверки --
step "$M_STEP_ENV"
[ -d "$HOME/printer_data/config" ] || die "$M_NO_PD_CFG"
[ -d "$HOME/klipper" ]             || die "$M_NO_KLIPPER"
info "MainsailOS: OK"

# Стоковый printer.cfg (переименовывать не нужно - ищем по типовым путям).
# Признак УЖЕ собранного mainline-конфига - ttyAMA0 (голова на GPIO-UART малины).
# ВНИМАНИЕ: [include MCU_ID.cfg] есть и в СТОКОВОМ конфиге QIDI - по нему отличать НЕЛЬЗЯ.
STOCK=""
for p in "$HOME/printer.cfg" "$HOME/stock/printer.cfg" "$KIT/printer.cfg" "$HOME/printer_stock_base.cfg" "$KIT/stock_default/printer.cfg"; do
    if [ -f "$p" ] && ! grep -q "/dev/ttyAMA0" "$p" 2>/dev/null; then STOCK="$p"; break; fi
done
[ -n "$STOCK" ] || die "your stock printer.cfg was not found.
   Copy it from the native QIDI host and put it in ~/ :
     scp mks@<PRINTER_IP>:~/printer_data/config/printer.cfg ./
     scp printer.cfg klipper@<RPI_IP>:~/"
info "Стоковый конфиг: $STOCK"
if [ "$ONLY_BOX" = 0 ] && [ "$ONLY_FLASH" = 0 ] && [ "$ONLY_CONFIG" = 0 ]; then
    python3 "$KIT/render_heaters.py" "$STOCK" "$KIT/config_ready/q2_heaters_order.cfg" \
        || die "проверьте штатные настройки нагревателей в printer.cfg"
fi

# UART-тулзы для прошивки головы
if [ -d "$KIT/qidi_uart_tools" ]; then
    cp -f "$KIT"/qidi_uart_tools/* "$HOME/" 2>/dev/null
    chmod +x "$HOME"/hid-flash "$HOME"/serial_com "$HOME"/serial_com_dict \
             "$HOME"/zlib_decompress "$HOME"/json_reader 2>/dev/null
    info "$M_UART_COPIED"
fi
for t in hid-flash serial_com serial_com_dict zlib_decompress json_reader; do
    [ -x "$HOME/$t" ] || die "нет тулзы ~/$t (должна быть в qidi_uart_tools/)"
done
chmod +x "$KIT"/*.sh "$KIT"/*.py 2>/dev/null

# ===========================================================================
# --only-box: ТОЛЬКО собрать и прошить БОКС (MMU). Добавлено 2026-09-25.
#
# СЦЕНАРИЙ: система уже стоит на mainline Klipper, человек докупил бокс QIDI
# и он пришёл со СТОКОВОЙ прошивкой. Гнать полный прогон незачем: платы MAIN
# и THR работают, Klipper и Happy Hare установлены. Нужна только прошивка бокса
# и включение mmu-секций.
#
# Что делает: собирает klipper.bin под STM32F401 (конфиг .box_mcu.config из
# комплекта) -> шьёт через COLOR BOOT (flash_box.sh) -> box_toggle.sh auto
# включает mmu-секции -> рестарт Klipper. Больше НИЧЕГО не трогает.
#
# 🚨 Требует, чтобы бокс был НА ШИНЕ (USB-кабель подключён). Иначе выходит с ошибкой.
# ===========================================================================
if [ $ONLY_BOX = 1 ]; then
    step_plain "--only-box: прошивка БОКСА (MMU), остальное не трогаем"
    box_find >/dev/null 2>&1 || die "бокса нет на шине — проверьте USB-кабель бокса"
    [ -d "$HOME/klipper" ] || die "нет ~/klipper — сначала поставьте Klipper (полный прогон install-all.sh)"
    [ -f "$KIT/.box_mcu.config" ] || die "$M_NO_BOXCFG"

    sudo systemctl stop klipper 2>/dev/null; sleep 2
    cd "$HOME/klipper" || die "cd klipper"
    cp "$KIT/.box_mcu.config" .config || die "$M_NO_BOXCFG"
    make olddefconfig >/dev/null 2>&1
    BADDR=$(grep '^CONFIG_FLASH_APPLICATION_ADDRESS=' .config | cut -d= -f2)
    [ "$BADDR" = "0x8008000" ] || die "адрес приложения BOX = $BADDR, ожидался 0x8008000"
    make clean -s >/dev/null 2>&1
    run_with_dots "building BOX firmware (2-4 min)" make -j4 || die "$M_BUILD_BOX"
    cp out/klipper.bin "$HOME/klipper_box.bin"
    info "собрано: klipper_box.bin ($(stat -c%s "$HOME/klipper_box.bin") B)"

    if "$KIT/flash_box.sh" "$HOME/klipper_box.bin" 2>&1 | grep -q "BOX ПРОШИТ УСПЕШНО"; then
        info "$M_BOX_FLASHED"
    else
        die "$M_BOX_FAIL"
    fi

    # serial бокса в mmu.cfg + включение mmu-секций (сам смотрит на шину)
    [ -x "$KIT/box_toggle.sh" ] && "$KIT/box_toggle.sh" auto 2>&1 | sed 's/^/  /'
    sudo systemctl start klipper 2>/dev/null
    restart_klipper_retry 3 150 || die "Klipper не поднялся после прошивки бокса"
    info "state: $(kstate)"
    echo ""
    echo "  Бокс прошит. Если Happy Hare ещё не установлен — прогоните install-all.sh целиком."
    exit 0
fi


# ------------------------------------------- связь со всеми тремя платами ---
# Проверяем ДО подтверждения, чтобы не выяснять на середине, что кабель не воткнут.
if [ $ONLY_CONFIG = 0 ]; then
    step "$M_STEP_LINK"
    sudo systemctl stop klipper 2>/dev/null; sleep 2
    PROBLEM=0

    # --- MAIN (USB) --- сток: QIDI_MAIN_V2_*, после перехода: stm32f407xx_*
    M_STOCK=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 2>/dev/null | head -1)
    M_MAIN=$(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1)
    if   [ -n "$M_STOCK" ]; then echo "$M_MAIN_STOCK"
    elif [ -n "$M_MAIN"  ]; then echo "$M_MAIN_ML"
    elif lsusb | grep -q "28e9:0189"; then
        echo "$M_MAIN_DFU"
        echo "$M_MAIN_DFU2"
    else
        echo "$M_MAIN_NONE"
        PROBLEM=1
    fi

    # --- BOX (USB) --- прошиваем на mainline (шаг 4). Детект обоих типов:
    #   сток QIDI_BOX_V2_* ИЛИ уже mainline stm32f401xc_*.
    B=$(ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 2>/dev/null | head -1)
    [ -z "$B" ] && B=$(ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1)
    if [ -n "$B" ]; then
        case "$B" in
            *stm32f401xc*) echo "$M_BOX_ML" ;;
            *)             echo "$M_BOX_STOCK" ;;
        esac
    else
        echo "$M_BOX_NONE"
        echo "$M_BOX_NONE2"
        echo "                  $M_BOX_NOT_FOUND"
    fi

    # --- THR (голова, UART) --- пассивное чтение, без reset. Занимает до 12с.
    # ★ console.py печатает идентификатор MCU в STDERR, поэтому нужен 2>&1:
    #   с "2>/dev/null" файл оказывался пустым и проверка ложно писала "НЕТ СВЯЗИ".
    # ★ Без фонового процесса с точками: под "exec > >(tee ...)" в начале скрипта
    #   вывод подпроцесса терялся, и результат опроса не доходил до grep.
    printf "$M_THR_PROBE"
    timeout 12 "$HOME/klippy-env/bin/python" "$HOME/klipper/klippy/console.py" -b 500000 /dev/ttyAMA0 </dev/null > /tmp/thr_probe.txt 2>&1 || true
    THR_V=$(grep -oE "KLP_MCU_THR_V2_[0-9.]+|v0\.[0-9.]+-[0-9]+" /tmp/thr_probe.txt 2>/dev/null | head -1)
    rm -f /tmp/thr_probe.txt
    if   [ -z "$THR_V" ]; then
        echo "$M_THR_NONE"
        PROBLEM=1
    elif echo "$THR_V" | grep -q "KLP_MCU"; then
        echo "  THR (голова) : ПОДКЛЮЧЕНА  [сток $THR_V]"
    else
        echo "  THR (голова) : ПОДКЛЮЧЕНА  [уже mainline $THR_V]"
    fi

    if [ $PROBLEM = 1 ]; then
        echo ""
        die "$M_NOT_ALL_ONLINE"
    fi
    echo ""
    echo "$M_ALL_ONLINE"
fi

# Happy Hare ставится ВСЕГДА - даже если бокса сейчас нет.
# Человек, купивший бокс позже, не должен проходить установку заново: бокс
# включается тумблером (Mainsail -> Machine -> Service Control -> mmu-toggle),
# а box_toggle.sh перед каждым стартом Klipper приводит конфиг в соответствие
# с тем, что реально на шине (см. шаг "Тумблер бокса" ниже).
WITH_BOX=1

if [ $ASSUME_YES = 0 ] && [ $ONLY_CONFIG = 0 ] && [ $ONLY_FLASH = 0 ] && [ $ONLY_BOX = 0 ]; then
    echo ""
    if [ $WITH_BOX = 1 ]; then
        echo "$M_PLAN_box0"
        echo "$M_PLAN_BOX2"
    else
        echo "$M_PLAN_NOBOX1"
        echo "$M_PLAN_NOBOX2"
        echo "$M_PLAN_NOBOX3"
    fi
    echo "$M_PLAN_TIME"
    printf "$M_CONTINUE"
    read -r ans </dev/tty
    [ "$ans" = "y" ] || { echo "$M_CANCELLED"; exit 0; }
fi

# ------------------------------------------ откат прошлой попытки установки --
# Если скрипт уже запускался и упал на середине - убираем следы, чтобы начать
# с чистого листа. Прошивки MCU это НЕ трогает (они в самих платах).
if [ $RESET_INSTALL = 1 ]; then
    step_plain "$M_RESET_PREV"
    sudo systemctl stop klipper KlipperScreen 2>/dev/null
    # * v4: добавлены q2_box_extras.cfg и chamber_heat_guard.cfg - их создаёт
    #   сам скрипт, но прежний список их не убирал: повторный прогон начинался
    #   НЕ с чистого листа (в printer.cfg оставались include на них).
    for f in "$CFG"/printer.cfg "$CFG"/MCU_ID.cfg "$CFG"/gcode_macro.cfg \
             "$CFG"/mmu_klipperscreen.conf "$CFG"/q2_box_extras.cfg \
             "$CFG"/chamber_heat_guard.cfg \
             "$CFG"/saved_variables.cfg "$HOME"/printer_stock_base.cfg; do
        [ -e "$f" ] && { rm -f "$f"; info "удалён $(basename "$f")"; }
    done
    for d in "$CFG"/mmu "$CFG"/mmu-2* "$CFG"/backup_hh_* "$CFG"/KAMP; do
        [ -e "$d" ] && { rm -rf "$d"; info "удалён $(basename "$d")/"; }
    done
    # * v4 именует бэкапы "<имя>.old-ГГГГММДД-ЧЧММСС" (v3 писал "printer-2026...")
    rm -f "$CFG"/*.bak_* "$CFG"/printer-2*.cfg "$CFG"/*.old-2* "$CFG"/*.cfg-old 2>/dev/null
    info "$M_CFG_CLEANED"
fi

# --------------------------------------------------- только конфиг и выход --
if [ $ONLY_CONFIG = 1 ]; then
    step "$M_STEP_REBUILD"
    python3 "$KIT/build_printer_cfg.py" || die "$M_CFG_BUILD"
    sudo systemctl restart klipper; sleep 20
    info "state: $(kstate)"
    exit 0
fi

# ---------------------------------------------------- 1. Klipper + патчи ----
if [ $SKIP_FLASH = 0 ]; then
    step "$M_STEP_KLIPPER"
    cd "$HOME" || die "cd ~"
    # Сначала ЛОКАЛЬНАЯ копия из offline/ - комплект должен ставиться без
    # интернета. Сеть остаётся запасным путём.
    if [ ! -d "$HOME/Qidi_Q2_Mainline_Klipper" ]; then
        if [ -f "$KIT/offline/qidi_q2_patches.tgz" ]; then
            tar xzf "$KIT/offline/qidi_q2_patches.tgz" -C "$HOME"
            info "$M_Q2_OFFLINE"
        else
            git_clone_progress https://github.com/MisterSheikh/Qidi_Q2_Mainline_Klipper.git "$HOME/Qidi_Q2_Mainline_Klipper" || die "clone MisterSheikh"
        fi
    fi
    # apply_patch требует ЧИСТЫЕ деревья обоих репо, иначе "Repository has local changes"
    # ★ 2026-09-25: ПИН ПОДНЯТ -541 -> -770 (ce7002bed). Проверено на железе:
    #   Klipper v0.13.0-770 работает с Happy Hare (ready, MMU 9 объектов,
    #   0 ошибок "Unable to save variable"). Прежний потолок -712 БОЛЬШЕ НЕ
    #   ДЕЙСТВУЕТ: коммит Klipper 332fbf236 "save_variables: Use threaded io"
    #   ломал старт с HH, но HH это починил своим PR #1007 (смёржен 03.08.2026).
    #   ★ CS1237 ТЕПЕРЬ В АПСТРИМЕ Klipper (klippy/extras/cs1237.py +
    #   src/sensor_cs1237.c, реализация Xiaoyue Cui) — наш патч на него БОЛЬШЕ
    #   НЕ НУЖЕН, накатываем только GD32-USB (см. ниже).
    # Коммита -770 нет в образе MainsailOS (он от даты сборки) -> подтягиваем.
    # Без сети откатываемся на -541, который в образе есть: установка пройдёт,
    # просто на старой версии (патч GD32-USB применим к обеим).
    # ★ 2026-11-25: ПИН ПОДНЯТ -770 -> релиз v0.14.0 (c9559fa04, 20.11.2026).
    #   CS1237 там в финальной редакции (#7394), USB-патч = PR #7390 (offline/
    #   q2_usb_only.patch, ниже). Проверено на железе: MAIN/THR/BOX на v0.14.0,
    #   полный прогон тензо-пробы.
    K541=187481e2514f30fbaa19241869f4485ab4289cea
    ( cd "$HOME/klipper" && git fetch -q origin master --tags 2>/dev/null ) || true
    if ( cd "$HOME/klipper" && git cat-file -e "$KLIPPER_PIN" 2>/dev/null ); then
        KTARGET="$KLIPPER_PIN"; info "Klipper -> $KLIPPER_PIN"
    else
        KTARGET="$K541"; warn "коммит v0.14.0 недоступен (нет сети?) — ставлю -541"
    fi
    ( cd "$HOME/klipper" && git reset --hard -q "$KTARGET" && git clean -qfd ) || true
    # katapult НЕ только ради flashtool.py: apply_patch.sh патчит и собирает сам
    # katapult (patches/katapult/0001-q2-mainboard-usb.patch), поэтому нужен
    # полноценный git-репозиторий, иначе "ERROR: Not a git repository".
    # Полный клон - 125МБ, из них 120МБ это lib/ с HAL всех архитектур.
    # В offline/ лежит урезанная копия (3МБ): оставлен только lib/stm32f4 -
    # MAIN на GD32F425 собирается именно как STM32F4.
    if [ ! -d "$HOME/katapult/.git" ]; then
        rm -rf "$HOME/katapult"
        if [ -f "$KIT/offline/katapult_slim.tgz" ]; then
            tar xzf "$KIT/offline/katapult_slim.tgz" -C /tmp
            mv /tmp/kt "$HOME/katapult"
            # apply_patch.sh требует git-репо: инициализируем на месте
            ( cd "$HOME/katapult" && git init -q               && git add -A               && git -c user.email=offline@local -c user.name=offline                    commit -qm "katapult offline snapshot" ) 2>/dev/null
            info "$M_KATAPULT_OFFLINE"
        else
            git_clone_progress https://github.com/Arksine/katapult.git "$HOME/katapult"
            ( cd "$HOME/katapult" && git reset --hard -q b0bf421 ) 2>/dev/null
        fi
    fi
    # Сброс к чистому дереву: apply_patch требует "no local changes".
    # В офлайн-снимке коммита b0bf421 нет, поэтому сначала пробуем его,
    # а если не вышло - сбрасываем к HEAD снимка.
    ( cd "$HOME/katapult" && (git reset --hard -q b0bf421 2>/dev/null || git reset --hard -q HEAD) && git clean -qfd ) || true
    # ★ 2026-09-25: НЕ apply_patch.sh, а ТОЛЬКО GD32-USB патч (4 файла).
    #   Полный 0001-*.patch содержит ещё CS1237, который УЖЕ В АПСТРИМЕ -770 ->
    #   конфликт "already exists in working directory". Свой срез лежит в
    #   offline/q2_usb_only.patch: usbotg.c + stm32/Kconfig + usb_cdc_ep.h + mcu.py.
    #   ★ 2026-11-25: патч заменён на PR #7390 (usbotg.c + stm32/Kconfig, EP0 16 байт,
    #   без udelay и без TRSYNC 0.050 — апстримные 0.025 проверены). Старый —
    #   offline/q2_usb_only.patch.pre014.
    #   🚨 Патч НЕ заменяется выбором MACH_STM32F407 в конфиге: GD32F425 требует
    #   иных регистров USB (PHYSEL не трогать, GCCFG PWRDWN|NOVBUSSENS|VBUSASEN|
    #   VBUSBSEN, DOEPTSIZ.STUPCNT, OEPINT-rearm). Без него плата нестабильно
    #   перечисляется после загрузчика и залипает приём CDC.
    #   ⚠️ ВЫБОР ПАТЧА ЗАВИСИТ ОТ ВЕРСИИ: на -770 CS1237 уже в апстриме -> нужен
    #      только USB-срез; на -541 (фолбэк без сети) его там НЕТ -> нужен полный.
    if [ "$KTARGET" = "$KLIPPER_PIN" ] && [ -f "$KIT/offline/q2_usb_only.patch" ]; then
        ( cd "$HOME/klipper" && git apply "$KIT/offline/q2_usb_only.patch" ) || die "GD32-USB патч не применился"

        # ★ 2026-09-25: ФИКС DESYNC ТЕНЗО-АЦП. Апстримный sensor_cs1237.c
        # (добавлен 19.09, PR #7370) читает 27-й такт кадра CS1237 КАК ДАННЫЕ.
        # По даташиту это служебный импульс: он загоняет DOUT в высокое
        # состояние до готовности следующего замера, и его уровень зависит
        # от ТАЙМИНГА, а не от результата. На загруженном MCU головы
        # (mcu_awake=0.168 против 0.002 у MAIN/BOX — сам bit-bang и грузит)
        # это даёт ~30 ложных SERIAL_DATA_DESYNCHRONISED в секунду, и ЛЮБАЯ
        # проба падает: "Load cell sensor reported errors while probing".
        # Z-хоминг становится невозможен.
        # Проверено на железе: errors 30/с -> 0, force_g 0.1 в покое
        # (было -36 с дрейфом), хоминг заработал.
        # 📤 Отправлено в апстрим: Klipper3d/klipper PR #7384.
        #    Когда примут — этот блок можно убрать (git apply упадёт на
        #    уже применённом коде, поэтому проверяем --check).
        if [ -f "$KIT/offline/q2_cs1237_desync_fix.patch" ]; then
            if ( cd "$HOME/klipper" && git apply --check "$KIT/offline/q2_cs1237_desync_fix.patch" 2>/dev/null ); then
                ( cd "$HOME/klipper" && git apply "$KIT/offline/q2_cs1237_desync_fix.patch" )                     && info "патч: CS1237 27-й такт (ложный DESYNC тензо)"
            else
                info "CS1237-фикс: уже в апстриме — пропускаю"
            fi
        fi
        info "патч: GD32-USB (CS1237 из апстрима)"
    else
        ( cd "$HOME/Qidi_Q2_Mainline_Klipper" && bash apply_patch.sh ) || die "apply_patch"
        info "патч: полный (GD32-USB + CS1237)"
    fi
    # Katapult по-прежнему патчится своим файлом (там USB-патч тоже нужен)
    ( cd "$HOME/Qidi_Q2_Mainline_Klipper" && [ -f patches/katapult/0001-q2-mainboard-usb.patch ]         && git -C "$HOME/katapult" apply patches/katapult/0001-q2-mainboard-usb.patch 2>/dev/null ) || true
    info "$M_PATCHES_OK"

    # ★ cs1237: НАШ ФИКС БОЛЬШЕ НЕ НУЖЕН (проверено 2026-08-25; файл вынесен ВНЕ
    # ★ cs1237: НАШ ФИКС БОЛЬШЕ НЕ НУЖЕН (проверено 2026-08-25; файл вынесен
    #   ВНЕ комплекта, в _backups_20260924/retired_fixes/ — здесь только установка).
    # История: патч MisterSheikh содержал СТАРУЮ версию cs1237.py (лишний BulkDataQueue + нет
    # get_status) → на Klipper -711+ тензо-проба роняла klipper в shutdown. Мы клали свой
    # пофикшенный файл поверх. 2026-08-06 автор починил это САМ и добавил СВЕРХ нашего
    # обработку SAMPLE_MISSED (0x10000000) — отбраковку сэмплов, промазавших мимо готовности
    # данных при загруженном MCU ("harden sampling under MCU contention"). Наш файл ЗАТИРАЛ бы
    # эту доработку, поэтому убран.
    # ⚠️ sample_rate 1280->640 живёт ОТДЕЛЬНО (ниже, правит printer.cfg) и НЕ отменяется:
    #    SAMPLE_MISSED лечит КАЧЕСТВО сэмплов, а не НАГРУЗКУ. На 1280 bit-bang опрос
    #    перегружает THR — голова тупит и не поднимается после ребута (проверено).
    # Блок ниже оставлен как страховка: вернёшь файл в fixes/ — он снова ляжет поверх.
    if [ -f "$KIT/fixes/cs1237.py" ]; then
        cp "$KIT/fixes/cs1237.py" "$HOME/klipper/klippy/extras/cs1237.py"
        info "$M_CS1237_FIX"
    fi

    # ★ ВЕРНУТЬ СИМЛИНКИ HAPPY HARE.
    # Модули HH в klipper/klippy/extras/ - это СИМЛИНКИ на ~/Happy-Hare/extras/.
    # Для git они untracked, поэтому `git clean -qfd` выше их сносит, и Klipper
    # падает с "Section 'mmu_machine' is not a valid config section".
    # Сам ~/Happy-Hare при этом цел - достаточно пересоздать ссылки.
    if [ -d "$HOME/Happy-Hare/extras" ]; then
        ( cd "$HOME/klipper/klippy/extras" && rm -rf mmu           && for f in "$HOME"/Happy-Hare/extras/*; do ln -sf "$f" "$(basename "$f")"; done ) 2>/dev/null
        info "симлинки Happy Hare: восстановлены ($(ls -la "$HOME/klipper/klippy/extras" | grep -c "^l") pcs)"
    fi
fi

# ------------------------------------------------------- 2. Прошивка MCU ----
if [ $SKIP_FLASH = 0 ]; then
    step "$M_STEP_FLASH_MAIN"
    sudo systemctl stop klipper 2>/dev/null; sleep 2
    cd "$HOME/klipper" || die "cd klipper"
    # ВНИМАНИЕ: файлы СКРЫТЫЕ (имя начинается с точки) - обычный glob их не видит
    cp "$HOME/Qidi_Q2_Mainline_Klipper/klipper_patch/.main_mcu.config" .config 2>/dev/null \
        || die "$M_NO_DEFCONFIG_MAIN"
    # ★ 2026-09-28: флаг переименован STM32F4_GD32_USB_INIT_WORKAROUND -> STM32F4_GD32_USB
    #   (новый offline/q2_usb_only.patch). .main_mcu.config из репо Шейха несёт СТАРОЕ имя:
    #   без этой строки olddefconfig молча выкинет флаг и USB на MAIN НЕ ПОДНИМЕТСЯ.
    #   Старое имя не трогаем — оно нужно запасному пути через apply_patch.sh.
    grep -q '^CONFIG_STM32F4_GD32_USB=y' .config || echo 'CONFIG_STM32F4_GD32_USB=y' >> .config
    make olddefconfig >/dev/null 2>&1
    make clean -s >/dev/null 2>&1
    run_with_dots "building MAIN firmware (2-4 min)" make -j4 || die "$M_BUILD_MAIN"
    cp out/klipper.bin "$HOME/klipper_main.bin"
    info "собрано: klipper_main.bin ($(stat -c%s "$HOME/klipper_main.bin") B)"

    MAIN=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_* /dev/serial/by-id/usb-Klipper_stm32f407xx_* 2>/dev/null | head -1)
    if [ -n "$MAIN" ]; then
        info "MAIN: $MAIN"
        "$HOME/klippy-env/bin/python" "$HOME/katapult/scripts/flashtool.py" -d "$MAIN" -r >/dev/null 2>&1
        # Плата проходит ДВЕ стадии: MKS DRIVER_BOOT (28e9:018a) -> GD32 ROM DFU (28e9:0189).
        #
        # ★ ВАЖНО ПРО ТАЙМИНГ: со СТОКОВОЙ прошивкой QIDI переход занимает ~40с,
        #   с mainline - ~12с. При этом flashtool.py сам печатает
        #   "Waiting for USB Reconnect......timed out" и завершается ДО того,
        #   как плата реально войдёт в DFU. Это НЕ ошибка: запрос дошёл,
        #   плата переходит позже. Поэтому ждём появления 0189 своим циклом
        #   (до 90с) и шьём сразу, как увидели.
        #
        # Фиксированная пауза не годится ещё и потому, что окно DFU не вечное:
        # если не начать шить, плата стартует обратно в рабочий режим.
        printf "$M_WAIT_DFU"
        # * РЕТРАИ (найдено на железе 2026-09-08): запрос в бутлоадер НЕ ВСЕГДА
        #   срабатывает с первого раза - плата остаётся в рабочем режиме.
        #   Проверено вручную: попытка 1 - мимо, попытка 2 - вошёл за 13с.
        #   Раньше была ОДНА попытка и die по таймауту 90с.
        #   Внимание: lsusb под sudo, иначе бывает LIBUSB_ERROR_ACCESS.
        DFU_OK=0
        for dfutry in 1 2 3; do
            for i in $(seq 1 45); do
                sudo lsusb | grep -q "28e9:0189" && { DFU_OK=1; break; }
                printf "."; sleep 1
            done
            [ "$DFU_OK" = 1 ] && { printf " вошёл (попытка %s)
" "$dfutry"; break; }
            printf "
  попытка %s не удалась, повторяю запрос
  " "$dfutry"
            MAIN_RETRY=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1)
            [ -z "$MAIN_RETRY" ] && break
            "$HOME/klippy-env/bin/python" "$HOME/katapult/scripts/flashtool.py" -d "$MAIN_RETRY" -r >/dev/null 2>&1 || true
        done
    elif lsusb | grep -q "28e9:0189"; then
        # Плата уже в DFU (например, прошлый запуск прервали на этом шаге) - шьём как есть
        info "$M_MAIN_IN_DFU"
    else
        die "$M_MAIN_NOT_FOUND"
    fi
    sudo lsusb | grep -q "28e9:0189" || die "the board did not enter GD32 DFU (28e9:0189) within 90s.
   Check the USB cable RPi<->MAIN (the stock QIDI crimp can be flaky)."
    # offset 0x08008000 - стоковый MKS-бутлоадер занимает первые 32КБ. sudo обязателен.
    sudo dfu-util -a 0 -s 0x08008000:leave -D "$HOME/klipper_main.bin" 2>&1 | grep -qi "successfully" \
        || die "$M_DFU_FAILED"
    # После ":leave" плате нужно время на выход из DFU и перечисление по USB.
    # 15с не хватает - ждём до 60с, пока не появится by-id новой прошивки.
    printf "$M_MAIN_FLASHED"
    MAIN_UP=0
    for i in $(seq 1 60); do
        printf "."
        sleep 1
        if ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 >/dev/null 2>&1; then MAIN_UP=1; break; fi
        # если плата так и висит в DFU - повторяем leave-запрос
        if [ "$i" = "30" ] && lsusb | grep -q "28e9:0189"; then
            printf " [still in DFU, retrying exit]"
            sudo dfu-util -a 0 -s 0x08008000:leave -D "$HOME/klipper_main.bin" >/dev/null 2>&1
        fi
    done
    printf "\n"
    [ $MAIN_UP = 1 ] || die "MAIN was flashed but did not come up on USB within 60s.
   Check: lsusb (is 28e9:0189 still hanging) and ls /dev/serial/by-id/"
    info "MAIN на шине: $(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 | head -1)"

    step "$M_STEP_FLASH_THR"
    cd "$HOME/klipper" || die "cd klipper"
    # ВНИМАНИЕ: файлы СКРЫТЫЕ (имя начинается с точки) - обычный glob их не видит
    cp "$HOME/Qidi_Q2_Mainline_Klipper/klipper_patch/.th_mcu.config" .config 2>/dev/null \
        || die "$M_NO_DEFCONFIG_THR"

    # ★ ОБЯЗАТЕЛЬНАЯ КОРРЕКЦИЯ РАЗМЕРА БУТЛОАДЕРА
    # В defconfig MisterSheikh выбран STM32_FLASH_START_2000 (8КБ) - это путь через
    # KATAPULT. Мы шьём через СТОКОВЫЙ MKS-бутлоадер, он занимает 32КБ, поэтому
    # нужен STM32_FLASH_START_8000. С неверным адресом голова прошьётся "успешно",
    # но НЕ запустится: таблица векторов будет указывать не туда.
    #
    # ВАЖНО: CONFIG_FLASH_APPLICATION_ADDRESS - ПРОИЗВОДНАЯ величина, она выводится
    # из STM32_FLASH_START_* (см. src/stm32/Kconfig). Править её напрямую бесполезно -
    # make olddefconfig вернёт значение обратно. Менять надо сам выбор бутлоадера.
    sed -i 's/^CONFIG_STM32_FLASH_START_2000=y/# CONFIG_STM32_FLASH_START_2000 is not set/' .config
    sed -i 's/^# CONFIG_STM32_FLASH_START_8000 is not set/CONFIG_STM32_FLASH_START_8000=y/' .config
    grep -q '^CONFIG_STM32_FLASH_START_8000=y' .config || echo 'CONFIG_STM32_FLASH_START_8000=y' >> .config
    # FLASH_SIZE не трогаем: olddefconfig всё равно вернёт дефолт 0x10000 (64КБ),
    # а образ THR ~40КБ и укладывается в него с запасом.
    make olddefconfig >/dev/null 2>&1

    ADDR=$(grep '^CONFIG_FLASH_APPLICATION_ADDRESS=' .config | cut -d= -f2)
    grep -E "FLASH_APPLICATION_ADDRESS|SERIAL_BAUD|FLASH_SIZE" .config | grep -v "is not set" | sed 's/^/    /'
    [ "$ADDR" = "0x8008000" ] || die "THR application address = $ADDR, expected 0x8008000.
   Check CONFIG_STM32_FLASH_START_8000 in ~/klipper/.config"
    make clean -s >/dev/null 2>&1
    run_with_dots "building THR firmware (2-4 min)" make -j4 || die "$M_BUILD_THR"
    cp out/klipper.bin "$HOME/klipper_thr.bin"
    info "собрано: klipper_thr.bin ($(stat -c%s "$HOME/klipper_thr.bin") B)"

    ok=0
    for try in 1 2 3 4 5; do
        info "заход $try..."
        if "$KIT/flash_thr.sh" "$HOME/klipper_thr.bin" 2>&1 | grep -q "ПРОШИТО УСПЕШНО"; then ok=1; break; fi
        sleep 5
    done
    [ $ok = 1 ] || die "$M_THR_FAIL5"
    info "$M_THR_FLASHED"

    # --- BOX (MMU) на mainline ---
    # Чип STM32F401xC (плата «F402RCT6» = тот же кристалл). HSE 8МГц, USB,
    # offset 0x8008000. Метод прошивки QIDI (flash_box.sh): serial_com reset ->
    # MKS COLOR BOOT -> hid-flash -> app стартует САМ, БЕЗ сброса питания.
    # 🔑 НЕ через flashtool -r/dfu-util (гонит в ST ROM DFU = тупик, leave вешает).
    # Прошиваем ТОЛЬКО если бокс на шине (сток QIDI_BOX_V2 или уже mainline f401xc).
    if box_on_bus; then
        step "$M_STEP_FLASH_BOX"
        cd "$HOME/klipper" || die "cd klipper"
        cp "$KIT/.box_mcu.config" .config || die "$M_NO_BOXCFG"
        make olddefconfig >/dev/null 2>&1
        BADDR=$(grep '^CONFIG_FLASH_APPLICATION_ADDRESS=' .config | cut -d= -f2)
        [ "$BADDR" = "0x8008000" ] || die "адрес приложения BOX = $BADDR, ожидался 0x8008000"
        grep -E "MACH_STM32F401|CLOCK_REF_FREQ|FLASH_APPLICATION_ADDRESS|USBSERIAL" .config \
            | grep -v "is not set" | sed 's/^/    /'
        make clean -s >/dev/null 2>&1
        run_with_dots "building BOX firmware (2-4 min)" make -j4 || die "$M_BUILD_BOX"
        cp out/klipper.bin "$HOME/klipper_box.bin"
        info "собрано: klipper_box.bin ($(stat -c%s "$HOME/klipper_box.bin") B)"
        # прошивка через COLOR BOOT (без сброса питания)
        if "$KIT/flash_box.sh" "$HOME/klipper_box.bin" 2>&1 | grep -q "BOX ПРОШИТ УСПЕШНО"; then
            info "$M_BOX_FLASHED"
        else
            die "$M_BOX_FAIL"
        fi
    else
        info "$M_BOX_SKIP"
    fi
fi

# --only-flash: только пересобрать и прошить обе платы. Нужен ПОСЛЕ обновления
# Klipper (git pull): хост уходит на новую версию, а платы остаются на старой,
# и Klipper падает с "MCU Protocol error" / несовпадением версий.
# Конфиги, Happy Hare и KlipperScreen при этом не трогаем.
if [ $ONLY_FLASH = 1 ]; then
    info "$M_FW_RELOADED"
    restart_klipper_retry 3 150 || die "$M_KLIPPER_AFTER_FLASH"
    info "state: $(kstate)"
    echo ""
    echo "$M_CHECK_PROBE"
    echo "  curl -s http://localhost:7125/printer/objects/query?load_cell_probe | grep -o '\"is_calibrated\": [a-z]*'"
    exit 0
fi

# ------------------------------------------- 3. systemd drop-in для THR -----
step "$M_STEP_PAUSE"
# После reset голова молчит ~11.0с (стоковый MKS-бутлоадер держит окно перед
# передачей управления приложению; замерено 11.03/11.04/11.03 - константа).
# Klipper столько не ждёт и падает на identify_response. Симптом плавающий -
# легко принять за плохой кабель. Дело НЕ в кабеле.
sudo mkdir -p /etc/systemd/system/klipper.service.d
sudo tee /etc/systemd/system/klipper.service.d/10-thr-wait.conf >/dev/null <<'EOF'
[Service]
ExecStartPre=/bin/sleep 3
EOF
sudo systemctl daemon-reload
info "$M_DROPIN_OK"

# --- Wi-Fi: отвал SDIO у BCM43455 ------------------------------------------
# Симптом: работает нормально, потом ФРИЗИТ КАМЕРА, следом отваливается веб-морда
# целиком, помогает только перезагрузка. ★ХОСТ ПРИ ЭТОМ ЖИВ - печать доходит до
# конца, падает только сеть.
# Причина НЕ в эфире и не в нагрузке: в dmesg сыплется шина SDIO между SoC и
# Wi-Fi-чипом (brcmf_sdio_txfail / HW header checksum error / rxctl resumed on
# timeout), линк деградирует 433 -> 195 Мбит/с. Замеры в момент фриза: CPU 93%
# idle, сигнал -51 dBm, throttled=0x0 - всё здорово, кроме шины.
# Принтер питается от сети, экономить не на чем:
#   roamoff=1   - не роумиться; скан в поисках другой точки = всплеск SDIO-трафика
#   txglomsz=1  - не склеивать tx-пакеты в одну SDIO-передачу; именно на длинных
#                 цепочках и вылезают checksum-ошибки
# ⚠️ Применяется ТОЛЬКО ПОСЛЕ ПЕРЕЗАГРУЗКИ: модуль держит SDIO-устройство и на
#    живой системе не выгружается (modprobe -r рвёт связь, но метка загрузки в
#    dmesg остаётся старой).
# ★ Проверять применение: sudo cat /sys/module/brcmfmac/parameters/roamoff (=1;
#   без sudo будет Permission denied и ложное "пусто"). txglomsz в sysfs НЕ
#   экспортируется - смотреть sudo modprobe --showconfig | grep brcmfmac.
# ★ Результат: 17 часов работы, 0 ошибок SDIO (было 69 за сеанс).
sudo tee /etc/modprobe.d/brcmfmac-q2.conf >/dev/null <<'EOF'
options brcmfmac roamoff=1 txglomsz=1
EOF

# --- Постоянный журнал ------------------------------------------------------
# Raspberry Pi OS ШТАТНО кладёт /usr/lib/systemd/journald.conf.d/
# 40-rpi-volatile-storage.conf со Storage=volatile (бережёт SD) - журнал живёт в
# памяти и СТИРАЕТСЯ при каждой перезагрузке. Из-за этого причина отвала сети или
# внезапного ребута исчезает раньше, чем её успеваешь прочитать.
# ⚠️ Правка самого journald.conf НЕ РАБОТАЕТ: drop-in перебивает основной файл.
#    Нужен свой drop-in с большим номером.
# ⚠️ Каталог /var/log/journal/<machine-id> systemd сам НЕ создаёт - если его нет,
#    журнал молча остаётся в /run/log/journal. Создаём вручную.
sudo mkdir -p /etc/systemd/journald.conf.d
sudo tee /etc/systemd/journald.conf.d/99-q2-persistent.conf >/dev/null <<'EOF'
[Journal]
Storage=persistent
SystemMaxUse=200M
EOF
sudo mkdir -p "/var/log/journal/$(cat /etc/machine-id)"
sudo systemd-tmpfiles --create --prefix /var/log/journal >/dev/null 2>&1 || true
sudo systemctl restart systemd-journald >/dev/null 2>&1 || true
info "Wi-Fi (SDIO) и постоянный журнал настроены (brcmfmac применится после ребута)"

# --- ExecStop: гашение выходов MCU при ВЫКЛЮЧЕНИИ хоста -----------------------
# БП общий: при выключении хоста силовое 24В ОСТАЁТСЯ. klippy по SIGTERM умирает
# без klippy:shutdown -> выходы MCU замирают включёнными (свет горит, кулеры крутят,
# hotend_fan висит пока хотенд >50°). ExecStop шлёт config_reset всем MCU
# (klipper_off_reset.sh -> FIRMWARE_RESTART) -> пины в дефолт -> всё гаснет разом.
# ★ ОТДЕЛЬНО от аварии печати: shutdown_speed:1.0 у hotend/board fan НЕ трогаем
#   (при M112/ошибке печати кулеры ДОЛЖНЫ дуть — защита от heat creep). Выключение
#   и авария — разные события, разные механизмы. Проверено живьём (config_reset
#   гасит и горячий hotend_fan; systemctl stop за ~3с, без залипания).
if [ -f "$KIT/klipper_off_reset.sh" ]; then
    chmod +x "$KIT/klipper_off_reset.sh"
    sudo tee /etc/systemd/system/klipper.service.d/30-hard-off.conf >/dev/null <<EOF
[Service]
ExecStop=$KIT/klipper_off_reset.sh
TimeoutStopSec=20
EOF
    sudo systemctl daemon-reload
    info "$M_EXECSTOP_OK"
fi

# ------------------------------------------------------ moonraker-timelapse --
# 🚨 config_ready/printer.cfg содержит [include timelapse.cfg]. Без установки
#    Klipper НЕ СТАРТУЕТ: "Error loading template ... timelapse.cfg".
#    (В комплекте v3 была та же дыра — timelapse доставлялся руками.)
# Ставится в ТРИ шага: репозиторий + макрос для Klipper + компонент Moonraker.
if [ $SKIP_STACK = 0 ]; then
    step_plain "moonraker-timelapse"
    if [ ! -d "$HOME/moonraker-timelapse" ]; then
        git_clone_progress "https://github.com/mainsail-crew/moonraker-timelapse.git"             "$HOME/moonraker-timelapse" --depth 1 || warn "timelapse: клон не удался"
    fi
    if [ -d "$HOME/moonraker-timelapse" ]; then
        # (1) макрос для Klipper
        # MainsailOS может уже держать timelapse.cfg СИМЛИНКОМ на этот же файл —
        # тогда cp ругается "are the same file". Копируем только если это не он.
        if [ ! -e "$CFG/timelapse.cfg" ] || \
           [ "$(readlink -f "$CFG/timelapse.cfg")" != "$(readlink -f "$HOME/moonraker-timelapse/klipper_macro/timelapse.cfg")" ]; then
            cp -f "$HOME/moonraker-timelapse/klipper_macro/timelapse.cfg" "$CFG/timelapse.cfg" && info "  timelapse.cfg"
        else
            info "  timelapse.cfg (уже на месте)"
        fi
        # (2) компонент Moonraker (симлинк, как делает штатный install.sh)
        ln -sf "$HOME/moonraker-timelapse/component/timelapse.py"                "$HOME/moonraker/moonraker/components/timelapse.py" 2>/dev/null
        # (3) секции в moonraker.conf: [timelapse] и запись update_manager
        MRC2="$CFG/moonraker.conf"
        if [ -f "$MRC2" ] && ! grep -q '^\[timelapse\]' "$MRC2"; then
            cat >> "$MRC2" <<'TLCONF'

[update_manager timelapse]
type: git_repo
primary_branch: main
path: ~/moonraker-timelapse
origin: https://github.com/mainsail-crew/moonraker-timelapse.git
managed_services: klipper moonraker

[timelapse]
output_path: ~/timelapse/
ffmpeg_binary_path: /usr/bin/ffmpeg
TLCONF
            info "  секции timelapse в moonraker.conf"
        fi
        mkdir -p "$HOME/timelapse"
    fi
fi



# ============================ ГОТОВЫЕ КОНФИГИ (слепок рабочего принтера) ====
#  ЗАЧЕМ: выше по скрипту конфиги собираются из чужих репозиториев и
#  доводятся десятком python-вставок. К 2026-08-20 объём собственных наработок
#  перерос этот способ (один gcode_macro.cfg - 1784 строки), и вставки начали
#  расходиться с реальностью: например, BOARD_FAN_KICK в скрипте оставался
#  СТАРЫЙ, без защиты от сбоя хоминга (та версия убила две печати).
#
#  Поэтому финальным шагом кладём ГОТОВЫЕ файлы - снятые с рабочего принтера
#  (точка GOOD_20260820_030410). Всё, что патчилось выше, перекрывается;
#  вставки оставлены как есть - они безвредны и служат историей решений.
#
#  ВНИМАНИЕ, ЧТО СЮДА НЕ КЛАДЁМ (индивидуально для каждой машины):
#     * MCU_ID.cfg        - ID плат, генерируется выше по факту шины
#     * saved_variables.cfg / mmu_vars.cfg - калибровки (bowden, rotation_
#       distance, z_offset, тензодатчик). Снимаются на КОНКРЕТНОМ принтере.
#     * mmu.cfg           - serial бокса, подставляет box_toggle.sh auto
#     * printer.cfg       - собирается из СТОКОВОГО файла пользователя: там
#       PID-калибровки под конкретное железо (extruder / heater_bed / chamber)
#
#  ПРИ ОБНОВЛЕНИИ ЭТИХ ФАЙЛОВ обновляй и слепок в Obsidian
#     (Устройства/QIDI Q2/Сборка mainline/), иначе разъедутся.
# --------------------------------------------------- 4. Сборка printer.cfg --
step "$M_STEP_BUILD_CFG"
# KAMP нужен: стоковый конфиг его подключает
if [ ! -d "$HOME/KAMP" ]; then
    if [ -d "$KIT/offline/KAMP/Configuration" ]; then
        mkdir -p "$HOME/KAMP"
        cp -r "$KIT/offline/KAMP/Configuration" "$HOME/KAMP/" 2>/dev/null
        info "$M_KAMP_OFFLINE"
    else
        git_clone_progress https://github.com/kyleisah/Klipper-Adaptive-Meshing-Purging.git "$HOME/KAMP"
    fi
fi
mkdir -p "$CFG/KAMP"
cp "$HOME/KAMP/Configuration"/*.cfg "$CFG/KAMP/" 2>/dev/null

MAIN_ID=$(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1)
[ -n "$MAIN_ID" ] || MAIN_ID=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 2>/dev/null | head -1)
[ -n "$MAIN_ID" ] || die "$M_MAIN_NO_USB"
cat > "$CFG/MCU_ID.cfg" <<EOF
[mcu]
serial: $MAIN_ID
restart_method: command
EOF
info "MCU_ID.cfg: $MAIN_ID"

# gcode_macro.cfg — подключается из printer.cfg, без него Klipper падает с
# "Include file gcode_macro.cfg does not exist". Берём mainline-версию из репо.
cp -f "$HOME/Qidi_Q2_Mainline_Klipper/config_changes/gcode_macro.cfg" "$CFG/gcode_macro.cfg" \
    || die "$M_NO_GCODE_MACRO"
info "$M_GCODE_COPIED"

# Макросы хоминга (_HOME_X/_HOME_Y/_HOME_XY/PRINTER_PARAM/BEEP) лежат ОТДЕЛЬНО,
# в personal_config_reference. Без них [homing_override] ссылается в пустоту и
# любой G28 падает.
python3 - <<'PYEOF'
import os, re
src = os.path.expanduser("~/Qidi_Q2_Mainline_Klipper/personal_config_reference/gcode_macro.cfg")
dst = os.path.expanduser("~/printer_data/config/gcode_macro.cfg")
if os.path.isfile(src):
    s = open(src, encoding="utf-8").read()
    cfg = open(dst, encoding="utf-8").read()
    added = []
    for name in ["PRINTER_PARAM", "BEEP", "_HOME_X", "_HOME_Y", "_HOME_XY"]:
        if "[gcode_macro %s]" % name in cfg:
            continue
        m = re.search(r"^\[gcode_macro %s\]\n(?:(?!^\[).*\n)*" % re.escape(name), s, flags=re.M)
        if m:
            cfg = cfg.rstrip() + "\n\n" + m.group(0).rstrip() + "\n"
            added.append(name)
    open(dst, "w", encoding="utf-8").write(cfg)
    print("  макросы хоминга:", ", ".join(added) if added else "(уже были)")
PYEOF

# Пинок моторов для board_fan (охлаждение малины).
# [controller_fan] при старте ставит last_on = idle_timeout, поэтому вентилятор
# держит 0, пока моторы НИ РАЗУ не включались. На чистой установке моторы при
# старте сами не дёргаются -> малина греется до ~60C в простое.
# ★ callback controller_fan тикает РАЗ В СЕКУНДУ: если включить/выключить моторы
#   быстрее (G4 P200/P500) - он не увидит active=True и пинок НЕ сработает.
#   Держим 2.5 с. Задержка 15 с - ждём готовности MCU/controller_fan.
python3 - <<'PYEOF'
import os
dst = os.path.expanduser("~/printer_data/config/gcode_macro.cfg")
cfg = open(dst, encoding="utf-8").read()
if "BOARD_FAN_KICK" in cfg:
    print("  BOARD_FAN_KICK: (уже был)")
else:
    cfg = cfg.rstrip("\n") + """

[delayed_gcode BOARD_FAN_KICK]
initial_duration: 15.0
gcode:
    SET_STEPPER_ENABLE STEPPER=stepper_z ENABLE=1
    G4 P2500
    M84
    RESPOND MSG="board_fan: motor kick done -> idle_speed 30% active"
"""
    open(dst, "w", encoding="utf-8").write(cfg)
    print("  BOARD_FAN_KICK: добавлен (пинок моторов для board_fan)")
PYEOF

# KAMP: включить LINE_PURGE и SMART_PARK.
# В дефолтном KAMP_Settings.cfg все [include] закомментированы -> слайсер зовёт
# LINE_PURGE и получает "Unknown command" (нет prime-линии).
# ★ ГРАБЛИ: пути в дефолте записаны как "./KAMP/Line_Purge.cfg", но сам файл уже
#   ЛЕЖИТ внутри KAMP/ -> получается KAMP/./KAMP/... -> "Include file does not
#   exist" и Klipper НЕ СТАРТУЕТ. Правильно: "./Line_Purge.cfg".
python3 - <<'PYEOF'
import os, re
p = os.path.expanduser("~/printer_data/config/KAMP/KAMP_Settings.cfg")
if os.path.isfile(p):
    s = open(p, encoding="utf-8").read()
    orig = s
    for name in ["Adaptive_Meshing", "Line_Purge", "Smart_Park"]:
        # раскомментировать и починить путь (убрать лишний KAMP/)
        s = re.sub(r"^#?\[include \./(?:KAMP/)?%s\.cfg\]" % name,
                   "[include ./%s.cfg]" % name, s, flags=re.M)
    # purge_margin: отступ линии продувки от габарита детали.
    # Дефолт 10 мм. KAMP считает зону от bounding box МОДЕЛИ, а кайма (brim)
    # выходит за него -> при кайме 15 мм линия ложилась ПРЯМО НА КАЙМУ.
    # Замер: purge start Y=102.694, деталь с Y=112.694 -> ровно 10 мм.
    # 20 = кайма 15 + запас 5.
    s = re.sub(r"^(variable_purge_margin\s*:\s*)\S+", r"\g<1>20", s, flags=re.M)
    if s != orig:
        open(p, "w", encoding="utf-8").write(s)
        print("  KAMP: LINE_PURGE + SMART_PARK включены (пути исправлены), purge_margin=20")
    else:
        print("  KAMP: (уже настроен)")
PYEOF

# Стоковая последовательность старта печати (PRINT_START / CLEAR_NOZZLE /
# MOVE_TO_TRASH / set_zoffset) - портирована 1:1 из заводской прошивки QIDI.
#
#  ЗАЧЕМ (что даёт против дефолтного mainline-PRINT_START):
#   * ЧИСТКА СОПЛА перед пробами. Тензо-проба касается стола СОПЛОМ - налипшая
#     нашлёпка даёт ложное срабатывание, Z0/Z_TILT/сетка врут.
#   * ЗАГРУЗКА ПРУТКА над мусоркой, соплом уже горячим (оозе падает в мусорку,
#     чистка его заодно убирает). В slicer-gcode загрузка НЕ нужна.
#   * РАЗДЕЛЕНИЕ НАГРУЗКИ НА БП: стол на прогрев -> сопло 250 для чистки ->
#     сопло сброс на 140 -> ждём стол -> и только в конце сопло на печатную.
#     Родной БП не тянет параллельный прогрев стола и хотэнда.
#   * set_zoffset - на mainline его НЕТ, а PRINT_START его вызывает
#     -> макрос тихо обрывался и z_offset НИКОГДА не применялся.
#
#  ОТЛИЧИЯ от стока (вынужденные): убраны G4 P30000 x3 (90 с пустых пауз -
#  M190/M191 сами блокируют до прогрева), G29 -> BED_MESH_CALIBRATE ADAPTIVE=1
#  (карта только под деталью, а не весь стол), CUT_FILAMENT_1 -> Happy Hare.
if [ -f "$KIT/stock_print_start.cfg" ]; then
    step "$M_STEP_PRINT_START"
    python3 - "$KIT/stock_print_start.cfg" "$CFG/gcode_macro.cfg" <<'PYEOF'
import sys, io, re
src = sys.argv[1]
dst = sys.argv[2]
new = io.open(src, encoding="utf-8").read()
cfg = io.open(dst, encoding="utf-8").read()

# убрать старые версии этих макросов, если есть
for name in ["PRINT_START", "CLEAR_NOZZLE", "MOVE_TO_TRASH", "set_zoffset"]:
    m = re.search(r"^\[gcode_macro %s\]\n(?:(?!^\[).*\n)*" % re.escape(name), cfg, flags=re.M)
    if m:
        cfg = cfg[:m.start()] + cfg[m.end():]

cfg = cfg.rstrip("\n") + "\n\n\n" + new.strip() + "\n"
io.open(dst, "w", encoding="utf-8", newline="\n").write(cfg)

res = io.open(dst, encoding="utf-8").read()
for name in ["MOVE_TO_TRASH", "CLEAR_NOZZLE", "PRINT_START", "set_zoffset"]:
    n = len(re.findall(r"^\[gcode_macro %s\]" % re.escape(name), res, flags=re.M))
    print("  %-16s %d %s" % (name, n, "OK" if n == 1 else "!! ДУБЛЬ"))
PYEOF
    info "stock PRINT_START installed"
fi

# ★★★ ХОМИНГ Z ПО ТЕНЗЕ ★★★
# G28 Z через endstop НЕВОЗМОЖЕН: load_cell_probe делает пробу через
# probing_move (klippy/extras/load_cell_probe.py), а НЕ через endstop, а
# endstop_pin: PC3 - пин-ЗАГЛУШКА (физического концевика Z у Q2 нет).
# Голый "G28 Z" опрашивает мёртвый пин, всегда читает "сработан" и падает с
# "Endstop stepper_z still triggered after retract" - независимо от того,
# поджато сопло или нет. probe:z_virtual_endstop тоже не подходит: модуль
# отвечает "does not support 'probe:z_virtual_endstop', use a pin instead".
# Единственный путь: Z идёт через _HOME_Z (он зовёт PROBE), значит
# homing_override обязан ловить и Z -> axes:xyz.
python3 - <<'PYEOF'
import os
dst = os.path.expanduser("~/printer_data/config/gcode_macro.cfg")
s = open(dst, encoding="utf-8").read()
Q = chr(39)
done = []

# 1) override должен ловить Z
for a, b in (("axes:xy\n", "axes:xyz\n"), ("axes: xy\n", "axes: xyz\n")):
    if a in s:
        s = s.replace(a, b, 1); done.append("axes->xyz"); break

# 1.5) ★ ПОДЪЁМ Z ПЕРЕД ЛЮБЫМ ХОМИНГОМ XY.
#      Чистка/вытирание идут на Z-0.5 и Z-1.5 (сопло НИЖЕ плиты, у скребка).
#      Если в этот момент прилетит G28 (в т.ч. "G28 X Y" из _MMU_CUT_TIP -
#      он там БЕЗ подъёма), голова поедет к концевикам ПРЯМО ПО ПЛИТЕ.
#      Ловим в override - через него проходят ВСЕ G28.
#      Две ветки: Z отхомлен -> абсолютно; НЕ отхомлен -> Klipper запрещает
#      движение по оси, поэтому объявляем позицию SET_KINEMATIC_POSITION и
#      двигаем ОТНОСИТЕЛЬНО (тот же приём, что в ветке полного G28 ниже).
zguard = ("""    {% if QzQ in printer.toolhead.homed_axes %}
        {% if printer.gcode_move.gcode_position.z|float < 5.0 %}
            G90
            G1 Z5.0 F900
        {% endif %}
    {% endif %}

""".replace("QzQ", Q+"z"+Q))
marker = "    SET_STEPPER_ENABLE STEPPER=extruder enable=0\n"
if marker in s and "SET_KINEMATIC_POSITION Z={printer.toolhead.axis_maximum.z / 2}" not in s:
    s = s.replace(marker, marker + "\n" + zguard, 1); done.append("подъём Z перед хомингом")

# 2) ветка одиночного "G28 Z"
anchor = "    {% if " + Q + "X" + Q + " in params and " + Q + "Y" + Q + " in params %}\n        _HOME_XY\n    {% endif %}\n"
branch = ("""    # Одиночный "G28 Z" (endstop PC3 - заглушка, идём через PROBE).
    #   XY НЕ отхоумлены -> отвести стол, отхоумить XY, уехать в центр стола.
    #   XY отхоумлены    -> проба В ТЕКУЩЕЙ точке (нужно для восстановления
    #                       печати после обрыва - голову не гоняем).
    {% if QZQ in params and QXQ not in params and QYQ not in params %}
        {% if QxyQ not in printer.toolhead.homed_axes %}
            SET_KINEMATIC_POSITION Z={printer.toolhead.axis_maximum.z/2}
            _Z_CLEARANCE DISTANCE=5
            _HOME_XY
            G90
            G1 X{printer[QGMQ].max_x_position/2} Y{printer[QGMQ].max_y_position/2} F7800
            M400
        {% endif %}
        _HOME_Z
    {% endif %}
""".replace("QZQ", Q+"Z"+Q).replace("QXQ", Q+"X"+Q).replace("QYQ", Q+"Y"+Q)
   .replace("QxyQ", Q+"xy"+Q).replace("QGMQ", Q+"gcode_macro PRINTER_PARAM"+Q))
if anchor in s and "Одиночный" not in s:
    s = s.replace(anchor, anchor + "\n" + branch, 1); done.append("ветка G28 Z")

# 3) Общая ветка не должна ловить одиночный "G28 Z" - иначе он уйдёт в полный
#    хоуминг всех осей. (Рекурсивного "G28 Z" в mainline-конфиге уже нет:
#    там сразу _HOME_Z, но в стоковом QIDI встречается - обрабатываем оба.)
for a in ("        M400       \n        G28 Z\n", "        M400\n        G28 Z\n"):
    if a in s:
        s = s.replace(a, "        M400\n        _HOME_Z\n"); done.append("G28 Z->_HOME_Z"); break
for old_c in ("{% if " + Q+"X"+Q + " not in params and  " + Q+"Y"+Q + " not in params  %}",
              "{% if " + Q+"X"+Q + " not in params and " + Q+"Y"+Q + " not in params %}"):
    if old_c in s:
        s = s.replace(old_c,
            "{% if " + Q+"X"+Q + " not in params and " + Q+"Y"+Q + " not in params and "
            + Q+"Z"+Q + " not in params %}")
        done.append("условие общей ветки"); break

open(dst, "w", encoding="utf-8", newline="\n").write(s)
print("  хоминг Z по тензе:", ", ".join(done) if done else "(уже настроен)")
PYEOF

# ГЕЙТ калибровки тензо-пробы: без него PROBE на некалиброванной пробе
# гонит стол в сопло (Z_TILT воткнул стол вживую). Отдельный скрипт.
python3 "$KIT/add_probe_guard.py" "$CFG/gcode_macro.cfg" || true

if [ ! "$STOCK" -ef "$HOME/printer_stock_base.cfg" ]; then
    cp -f "$STOCK" "$HOME/printer_stock_base.cfg" || die "$M_BUILD_PRINTER"
fi
python3 "$KIT/build_printer_cfg.py" || die "$M_BUILD_PRINTER"

# ★ CS1237 sample_rate 1280 -> 640: mainline-конфиг ставит 1280 Гц, но bit-bang опрос
# тензо на 1280 Гц ПЕРЕГРУЖАЕТ прошивку THR (GD32) — mcu_awake=0.394 (39% CPU MCU) ->
# MCU не успевает ответить на identify при reset -> ГОЛОВА ЗАВИСАЕТ при рестарте.
# 40 Гц: mcu_awake=0.018 (норма), голова поднимается за 6с стабильно. Для пробы Z
# высокая частота не нужна (касание медленное). Доказано цифрами 2026-07-30.
if grep -q '^sample_rate: 1280' "$CFG/printer.cfg" 2>/dev/null; then
    sed -i "s/^sample_rate: 1280/sample_rate: 640/" "$CFG/printer.cfg"
    info "$M_CS1237_RATE"
fi

# saved_variables.cfg ОБЯЗАН начинаться с [Variables], иначе Klipper падает
# с "Unable to parse existing variable file" (установщик HH пишет туда без заголовка)
[ -s "$CFG/saved_variables.cfg" ] || printf '[Variables]\n' > "$CFG/saved_variables.cfg"
grep -q '^\[Variables\]' "$CFG/saved_variables.cfg" || sed -i '1i [Variables]' "$CFG/saved_variables.cfg"

restart_klipper_retry 2 120 || info "$M_NOT_READY_YET"
info "state: $(kstate)"

# ------------------------------------------ 5. АПСТРИМ Happy Hare v4 (MMU) ---
# Ставим ЧИСТЫЙ moggieuk/Happy-Hare, ветка development.
# ★ 2026-09-24: ПЕРЕКЛЮЧЕНО С v4 НА development. Причина: ветка v4 ЗАМОРОЖЕНА
#   на релизе 4.0.0 (31.08) — с тех пор туда НЕ БЫЛО НИ ОДНОГО мержа, и наших
#   смёрженных PR там НЕТ: в v4 профиль Kconfig.qidi_box без NFC-ридеров и без
#   MMU_GEAR_ROTATES_SPOOL (0 совпадений против 13 в development). Поставив v4,
#   получим РЕГРЕСС: не работают NFC и провороты катушек.
#   Автор (Discord, 21.09.2026): "All but the PR #1228 are merged into
#   development. This also now supports Kalico and will become the v4.1 release
#   in the near future" — то есть development = будущий релиз, не экспериментальная ветка.
#   ⚠️ В development с 23-24.09 лежит свежий TD-1 + рефакторинг TMC-меню
#   (#1253/#1254/#1256). Профиль qidi_box он не трогает, ключ
#   CONFIG_CHOICE_GEAR_TMC_NONE жив (генерируется макросом CHOICE_$(prefix)_TMC_NONE),
#   но обкатан только автором. Если установка вдруг падает на Kconfig —
#   откатиться на проверенный коммит: --branch development + git checkout 182ad97f.
# ★ В v4 у автора ЕСТЬ ШТАТНЫЙ ПРОФИЛЬ QIDI Box — своих конфигов железа больше
#   НЕ НУЖНО (в v3 мы клали q2_mmu/mmu_hardware.cfg с пинами вручную).
#   Профиль задаёт верно: пины гейтов и датчиков, !THR:PA1, 4 гейта,
#   VirtualSelector, rotation_distance 13.6, буфер tension ^box0:PB0.
#   1) git clone --branch v4 + make installer_venv
#   2) .mmu_config из 4 строк Kconfig -> make olddefconfig (БЕЗ menuconfig)
#   3) UNIT_NAME=box0 MCU_NAME=box0 HH_VERSION=4.0.0 make install
#   4) патчи кода (сушилка, второй отъезд после реза)
#   5) точечные правки конфигов — ровно те 15, которыми рабочая машина
#      отличается от чистой установки (сверено diff-ом, см. блок ниже)
#   6) реальный serial бокса подставляет box_toggle.sh
if [ $SKIP_STACK = 0 ] && [ $WITH_BOX = 1 ]; then
    step "$M_STEP_HH"

    # (1) клон апстрима
    # ==== HAPPY HARE v4 (Kconfig, БЕЗ интерактивного вопросника) ====
    # v3 ставился через `install.sh -i -z` + hh_auto.py (pty + ответы на меню).
    # В v4 установщик другой: Kconfig + make. Готовый .mmu_config + olddefconfig
    # = полностью неинтерактивно, hh_auto.py БОЛЬШЕ НЕ НУЖЕН.
    HH_REPO="$HOME/Happy-Hare"
    if [ ! -e "$HH_REPO" ]; then
        git_clone_progress "https://github.com/moggieuk/Happy-Hare.git" "$HH_REPO" --branch development \
            || die "$M_HH_CLONE_FAIL"
    fi
    git -C "$HH_REPO" diff --quiet HEAD -- || die "Happy Hare: сохраните локальные изменения перед установкой"
    if ! git -C "$HH_REPO" cat-file -e "$HH_PIN^{commit}" 2>/dev/null; then
        git -C "$HH_REPO" fetch origin "$HH_PIN" || die "$M_HH_CLONE_FAIL"
    fi
    git -C "$HH_REPO" checkout -B development "$HH_PIN" || die "$M_HH_CLONE_FAIL"
    [ -f "$HH_REPO/Makefile" ] || die "$M_HH_NO_INSTALL"

    info "$M_HH_INSTALLING"

    # venv установщика (Kconfig-тулзы)
    ( cd "$HOME/Happy-Hare" && make installer_venv ) >>"$LOG" 2>&1         || die "make installer_venv failed"

    # Профиль QIDI Box с буфером Q2 на PB0.
    cat > "$HOME/Happy-Hare/.mmu_config" <<'MMUCFG'
CONFIG_MMU_TYPE_QIDI_BOX_1_0=y
CONFIG_BOARD_TYPE_QIDI_BOX_2_0=y
CONFIG_TOOLHEAD_TYPE_QIDI_Q2=y
CONFIG_CHOICE_GEAR_TMC_NONE=y
CONFIG_OPTION_QIDI_BOX_BUFFER=y
CONFIG_UNIT_NAME="box0"
MMUCFG
    ( cd "$HOME/Happy-Hare" && . venv/bin/activate && make olddefconfig ) >>"$LOG" 2>&1         || die "make olddefconfig failed"

    # Наши правки дефолтов профиля (см. 07-hh-v4-notes.md):
    #   preload_endstop пусто = наследует хаб (дефолт none = слепой фикс.ход 200мм)
    #   скорости 120 (дефолт 50/80), homing_max 1500 (дефолт 200/100)
    MC="$HOME/Happy-Hare/.mmu_config"
    sed -i 's|^CONFIG_CHOICE_GATE_PRELOAD_ENDSTOP_NONE=y|# CONFIG_CHOICE_GATE_PRELOAD_ENDSTOP_NONE is not set|;
            s|^# CONFIG_CHOICE_GATE_PRELOAD_ENDSTOP_DEFAULT is not set|CONFIG_CHOICE_GATE_PRELOAD_ENDSTOP_DEFAULT=y|;
            s|^CONFIG_PARAM_GATE_PRELOAD_ENDSTOP=.*|CONFIG_PARAM_GATE_PRELOAD_ENDSTOP=""|;
            s|^CONFIG_PARAM_GATE_PRELOAD_HOMING_MAX=.*|CONFIG_PARAM_GATE_PRELOAD_HOMING_MAX=1500|;
            s|^CONFIG_PARAM_GEAR_HOMING_SPEED=.*|CONFIG_PARAM_GEAR_HOMING_SPEED=120|;
            s|^CONFIG_PARAM_GEAR_UNLOAD_SPEED=.*|CONFIG_PARAM_GEAR_UNLOAD_SPEED=120|;
            s|^CONFIG_PARAM_GEAR_SHORT_MOVE_ACCEL=.*|CONFIG_PARAM_GEAR_SHORT_MOVE_ACCEL=600|;
            s|^CONFIG_PARAM_EXTRUDER_HOMING_MAX=.*|CONFIG_PARAM_EXTRUDER_HOMING_MAX=1500|' "$MC" 2>/dev/null || true

    # ★ АВТОЗАМЕНА КАТУШЕК (EndlessSpool) — ВКЛЮЧАЕМ ОБА ФЛАГА (2026-09-24).
    #   Апстримный дефолт обоих = 0, то есть механизм выключен целиком.
    #   НУЖНЫ ИМЕННО ДВА (mmu.py:6423 'if endless_spool_enabled and endless_spool_on_load'):
    #     enabled  — подхват другой катушки при РУНАУТЕ на ходу;
    #     on_load  — загрузка, когда гейт ПУСТ. Без него HH валится в паузу
    #                «Gate N is empty (and EndlessSpool on load is disabled)».
    #   🚫 ГРУППЫ (endless_spool_groups) ЗДЕСЬ НЕ ЗАДАЁМ — их выставляет владелец
    #      ПОСЛЕ установки под реальные катушки: заменять PETG на ASA бессмысленно.
    #      Без групп HH раздаёт каждому гейту свою (0,1,2,3) = замены не произойдёт,
    #      это безопасное состояние. Настройка: веб-морда или
    #      MMU_ENDLESS_SPOOL_GROUPS GROUPS=0,1,1,0  (пары 0+3 и 1+2).
    #      🚨 Группы живут в ПЕРСИСТЕНТНОМ состоянии (mmu/mmu_vars.cfg,
    #         mmu_state_endless_spool_groups) и ПЕРЕКРЫВАЮТ конфиг — правка
    #         mmu.cfg на работающей машине ничего не даст.
    sed -i 's|^CONFIG_PARAM_ENDLESS_SPOOL_ENABLED=.*|CONFIG_PARAM_ENDLESS_SPOOL_ENABLED=1|;
            s|^CONFIG_PARAM_ENDLESS_SPOOL_ON_LOAD=.*|CONFIG_PARAM_ENDLESS_SPOOL_ON_LOAD=1|' "$MC" 2>/dev/null || true
    for k in ENDLESS_SPOOL_ENABLED ENDLESS_SPOOL_ON_LOAD; do
        grep -qE "^CONFIG_PARAM_${k}=1([[:space:]]|$)" "$MC" || printf 'CONFIG_PARAM_%s=1
' "$k" >> "$MC"
    done
    ( cd "$HOME/Happy-Hare" && . venv/bin/activate && make olddefconfig ) >>"$LOG" 2>&1 || true

    # ⚠️ Симлинки v3 в klippy/extras ломают make install (cp: same file -> Error 1)
    find "$HOME/klipper/klippy/extras" -maxdepth 2 -name "mmu*" -type l -delete 2>/dev/null || true
    rm -rf "$HOME/klipper/klippy/extras/mmu" 2>/dev/null || true

    # Имя box0 используется в секциях, именах файлов, датчиках и ссылках
    # на MCU. При повторном запуске устраняем пустую версию старого конфига HH.
    HHCFG_PRE="$CFG/mmu/base/mmu.cfg"
    if [ -f "$HHCFG_PRE" ]; then
        if grep -qE '^[[:space:]]*happy_hare_version[[:space:]]*:[[:space:]]*(#.*)?$' "$HHCFG_PRE"; then
            sed -i -E 's/^([[:space:]]*happy_hare_version[[:space:]]*:)([[:space:]]*)(#.*)?$/\1 4.0.0\2\3/' "$HHCFG_PRE"
            info "идемпотентность: пустой happy_hare_version -> 4.0.0 (иначе установщик HH падает)"
        elif ! grep -qE '^[[:space:]]*happy_hare_version[[:space:]]*:[[:space:]]*[0-9]+\.[0-9]+' "$HHCFG_PRE"; then
            info "идемпотентность: happy_hare_version не найден/нечисловой — установщик подставит дефолт"
        fi
    fi

    ( cd "$HH_REPO" && . venv/bin/activate &&
      UNIT_NAME=box0 MCU_NAME=box0 HH_VERSION="$(sed -n 's/^VERSION = "\(.*\)".*/\1/p' extras/mmu/mmu_constants.py)" make install ) >>"$LOG" 2>&1
    HH_RC=$?
    if [ "$HH_RC" != "0" ]; then
        echo ""; echo "$M_HH_CHECK_LOG"
        die "установщик Happy Hare v4 вернул код $HH_RC (см. $LOG)"
    fi
    [ -d "$CFG/mmu/base" ] || die "Happy Hare отработал, но $CFG/mmu/base не создана"

    # ⚠️ Правки happy_hare_version / i2c_bus / filament_heater НЕ здесь:
    #    они собраны в одном проверенном блоке ниже (см. "MMU-параметры v4").
    #    Прежние sed-ы отсюда убраны — они были написаны под формат v3
    #    ("ключ: значение") и на выровненном конфиге v4 молча не срабатывали.

    # ---- ПАТЧ СУШИЛКИ УПРАЗДНЁН (2026-09-24) -----------------------------
    #  Раньше здесь накатывался fixes/hh_v4_q2_dryer.py (4 цели). ВСЕ ЧЕТЫРЕ
    #  УЖЕ В АПСТРИМЕ ветки development — проверено на чистой установке:
    #    * gear_rotates_spool  -> атрибут VENDOR_PROFILES (mmu_unit.py:103/119/123),
    #      наш PR #1229 принят, но автор сделал АТРИБУТОМ, а патч добавлял МЕТОД
    #      того же имени -> атрибут экземпляра перекрывал его, метод был МЁРТВЫМ;
    #    * seed_from_gates     -> mmu_environment_manager.py:146-157 (наш комментарий дословно);
    #    * проворот при сушке  -> mmu_heater.py:186 уже читает gear_rotates_spool.
    #  Единственным эффектом патча осталось "Repo is dirty" в Moonraker.
    #  🚨 ПОБОЧНОЕ: грязный репозиторий БЛОКИРОВАЛ кнопку UPDATE в Mainsail.
    #     Теперь HH обновляемый. Наших правок в репозитории НЕТ (всё в конфигах),
    #     но обновление может принести изменения профиля — сверять после него.
    #  Сам файл вынесен ВНЕ комплекта: _backups_20260924/retired_fixes/.

    # ---- ПАТЧ МАКРОСА РЕЗА УПРАЗДНЁН (2026-09-23) -------------------------
    #  Раньше здесь патчился mmu_cut_tip.cfg: комментировалась строка
    #  "G1 X{pin_park_x_loc + safe_margin_x} ... # back up safe margin".
    #  ТЕПЕРЬ ЭТО ДЕЛАЕТСЯ ПАРАМЕТРОМ: safe_margin_xy = "0, 0" (ставится в
    #  python-блоке mmu_macro_vars ниже). При нуле строка не даёт смещения —
    #  отъезда нет, а симлинк mmu/macros/*.cfg на репозиторий HH остаётся
    #  ЦЕЛЫМ (патч его заменял копией, и правка жила вне обновлений HH).
    #  Автор апстрима подтвердил трактовку (PR #1228 -> #1244):
    #  "0,0 means no safe clearance needed". Проверено на печати 2026-09-23.
    #  Сам файл fixes/hh_v4_cut_tip_single_retreat.py оставлен в комплекте
    #  как справочник, но НЕ ВЫЗЫВАЕТСЯ.

    # ★ ИМЯ НАГРЕВАТЕЛЯ СУШИЛКИ - ОДНО НА ВЕСЬ СКРИПТ.
    #   Оно должно совпадать в ДВУХ местах: секция [heater_generic ...] ниже и
    #   'filament_heater' в mmu_hardware_box0.cfg (ставится в python-блоке).
    #   ⚠️ НАМЕРЕННО ОТЛИЧАЕТСЯ от дефолта апстрима "$(UNIT_NAME)_heater"
    #   (наш PR #1200). С UNIT_NAME=box0 дефолт был бы "box0_heater", а владельцу
    #   на экране нужно "Heater box0" - это нагреватель БОКСА, а не юнита.
    #   Поэтому имя задаётся ЯВНО и перекрывает дефолт профиля. Если этого не
    #   сделать, Klipper не стартует: секция [heater_generic heater_box0] здесь,
    #   а filament_heater смотрит на box0_heater ("could not be loaded").
    #   Побочно имя задаёт порядок в UI: KlipperScreen сортирует датчики по
    #   ПОЛНОМУ имени объекта, и 'heater_box0' (h) идёт после 'chamber' (c) -
    #   камера остаётся выше бокса. См. reference_q2_ui_sensor_order.
    HEATER_NAME="heater_box0"

    # ★ БЛОК СУШИЛКИ БОКСА: v4 его НЕ ГЕНЕРИТ, хотя профиль на него ссылается.
    #   Без box0_Env Klipper НЕ СТАРТУЕТ ([mmu_unit] ссылается), остальные секции
    #   нужны для работы сушилки. PID по воздуху, temp_a/b = аварийный порог.
    cat > "$CFG/q2_box_extras.cfg" <<BOXEXTRAS
# Сушилка бокса QIDI. v4 эти секции НЕ генерит - ставятся комплектом.
# ⚠️ [temperature_sensor box0_Env] здесь НЕ объявляем: v4 создаёт его сам
#    в mmu_hardware_box0.cfg (сверено с железом). Дубль = Klipper не стартует.
[heater_generic ${HEATER_NAME}]
heater_pin: box0:PA3
sensor_type: temperature_combined
sensor_list: temperature_sensor box0_Env
combination_method: mean
maximum_deviation: 100
min_temp: -100
max_temp: 70
control: pid
pid_Kp: 63.418
pid_Ki: 1.342
pid_Kd: 749.125

[verify_heater ${HEATER_NAME}]
max_error: 400
check_gain_time: 600

[temperature_sensor ${HEATER_NAME}_temp_a]
sensor_type: NTC 100K MGB18-104F39050L32
sensor_pin: box0:PC1
min_temp: -100
max_temp: 130

[temperature_sensor ${HEATER_NAME}_temp_b]
sensor_type: NTC 100K MGB18-104F39050L32
sensor_pin: box0:PC2
min_temp: -100
max_temp: 130

[heater_fan ${HEATER_NAME}_fan_a]
pin: box0:PA4
heater_temp: 45
heater: ${HEATER_NAME}
kick_start_time: 0.5
shutdown_speed: 1

[heater_fan ${HEATER_NAME}_fan_b]
pin: box0:PA5
heater_temp: 45
heater: ${HEATER_NAME}
kick_start_time: 0.5
shutdown_speed: 1

[controller_fan box0_board_fan]
pin: box0:PA6
heater: ${HEATER_NAME}
stepper: mmu_stepper box0_gear, mmu_stepper box0_gear_1, mmu_stepper box0_gear_2, mmu_stepper box0_gear_3
BOXEXTRAS
    grep -q 'q2_box_extras.cfg' "$CFG/printer.cfg"         || sed -i '/^\[include mmu\/macros/a [include q2_box_extras.cfg]' "$CFG/printer.cfg" 2>/dev/null || true

    # Параметры сушки: дефолт HUMIDITY=25 рвёт цикл за ~20 мин (датчик меряет ВОЗДУХ,
    # а не пластик). Интервал проворота 2 мин - при 5 PETG успевает подсесть.
    MPB="$CFG/mmu/base/mmu_parameters_box0.cfg"
    if [ -f "$MPB" ]; then
        sed -i 's|^heater_default_dry_humidity : 25|heater_default_dry_humidity : 10|' "$MPB" 2>/dev/null || true
        grep -q '^heater_rotate_interval' "$MPB"             || sed -i '/^heater_vent_interval/a heater_rotate_interval      : 2			# Интервал проворота катушек при сушке (мин)' "$MPB" 2>/dev/null || true
    fi

    info "$M_Q2CFG_OK"

    # ★ Q2-бокс БЕЗ ЭНКОДЕРА: авто-калибровка bowden (MMU_CALIBRATE_BOWDEN) требует
    # точки homing к экструдеру. Датчик головы (extruder_switch_pin !THR:PA1) для этого ЕСТЬ,
    # но апстримный HH ставит extruder_homing_endstop: none -> авто-bowden падает
    # ("No encoder or extruder entry sensor available"). Ставим 'extruder' -> homing по
    # датчику головы, авто-bowden работает без энкодера. (Проверено 2026-07-30.)
    # Авто-калибровка bowden БЕЗ ЭНКОДЕРА + рабочие скорости/дистанции под геометрию Q2.
    # Значения из ПРОВЕРЕННОГО референса bb_ref (рабочая машина). Геометрия Q2 (ЗАМЕРЕНО
    # вручную 2026-07-30): pre_gate(вход бокса)->хаб ~1140мм, хаб->голова(extruder) ~800мм.
    #  1) extruder_homing_endstop none->extruder — homing по датчику головы (!THR:PA1),
    #     иначе авто-bowden падает "No encoder or extruder entry sensor available".
    #  2) extruder_homing_max ->1500 — путь хаб->голова + запас (дефолт 80 обрывал homing).
    #  3) gate_homing_max ->1500 — путь pre_gate->хаб ~1140мм + запас. Автозахват и bowden
    #     хомят пруток до датчика хаба (mmu_gate); стоп по датчику. Лимит < пути -> bowden -1.
    #  4) gate_final_eject_distance ->1500 — HH НЕ калибрует участок pre_gate->хаб. MMU_EJECT
    #     гонит пруток назад до pre_gate; 1500 = верхний лимит, реальный стоп по датчику.
    #     Без этого (дефолт 0) MMU_EJECT НЕ выгружает катушку.
    #  5) gate_autoload=1 — бокс сам толкает пруток до хаба при вставке (стоп по датчику).
    #  6) СКОРОСТИ (bb_ref): gear_homing_speed 120 (автозахват до хаба), gear_unload_speed 120
    #     (выгрузка). Дефолтные 50 были ВДВОЕ медленнее -> долгая загрузка. gear_from_buffer_speed
    #     и gear_from_spool_speed 80 (подача филамента). gear_max_velocity 240 (потолок),
    #     gate_parking_distance 80 (парковка в гейте).
    # sed ловит ЛЮБОЕ текущее значение, чтобы повторный прогон не оставлял старое.
    MPARAM="$CFG/mmu/base/mmu_parameters_box0.cfg"
    MMUCFG_F="$CFG/mmu/base/mmu.cfg"
    MHW="$CFG/mmu/base/mmu_hardware_box0.cfg"

    # ★★★ ПОЧЕМУ PYTHON, А НЕ sed: v4 генерит конфиг С ВЫРАВНИВАНИЕМ
    #     ("gear_homing_speed           : 50"), а v3 писал "ключ: значение".
    #     Все прежние sed-ы вида 's/^ключ:.*/' на v4 МОЛЧА НЕ СРАБАТЫВАЮТ
    #     (проверено на сгенерённом файле 2026-09-07). Ниже — правка по regex
    #     с любым числом пробелов, с сохранением выравнивания и комментария.
    #
    # ★ ИСТОЧНИК ЗНАЧЕНИЙ: не память и не догадки, а DIFF рабочей машины против
    #   ЧИСТОЙ установки v4 (HH поставлен начисто в ~/hh_ref с изолированным
    #   KLIPPER_CONFIG_HOME, профиль = 4 строки Kconfig). Всё, что профиль автора
    #   уже задаёт верно (gate_homing_max 1500, gate_parking_distance -80,
    #   gate_final_eject_distance 1500, gate_autoload 1, endless_spool_enabled 0,
    #   form_tip_macro _MMU_CUT_TIP, extruder_homing_endstop extruder,
    #   sync_feedback_enabled 1, буфер tension ^box0:PB0, rotation_distance 13.6)
    #   НЕ ТРОГАЕМ — иначе будем чинить то, что не сломано.
    python3 - "$MPARAM" "$MMUCFG_F" "$MHW" "$HEATER_NAME" <<'PYPARAM'
import re, sys
mparam, mmucfg, mhw = sys.argv[1], sys.argv[2], sys.argv[3]
HEATER_NAME = sys.argv[4]   # имя [heater_generic ...] из q2_box_extras.cfg (см. bash выше)

def setkey(path, key, val, add_after=None, comment=""):
    """Заменить 'key <пробелы>: value', сохранив выравнивание и хвостовой коммент."""
    try:
        s = open(path, encoding="utf-8").read()
    except OSError:
        return False
    # ⚠️ [^\S\n] (горизонтальный пробел), НЕ \s: обычный \s* после ':' съедает
    #    перевод строки и у ПУСТОГО значения утаскивает следующие строки файла.
    pat = re.compile(r"^(%s[^\S\n]*:[^\S\n]*)([^\n#]*)(#[^\n]*)?$" % re.escape(key), re.M)
    m = pat.search(s)
    if m:
        # хвостовой комментарий отбиваем ОДНИМ разделителем: при пустом значении
        # накопление табов делало повторный прогон неидемпотентным.
        def _rep(x):
            v = str(val)
            # group(1) нормализуем сами (ключ + выравнивание + ': '), иначе при
            # ПУСТОМ значении уже вставленный таб попадает в g1 и растёт с каждым прогоном.
            head = x.group(1).rstrip()          # 'ключ   :'
            return head + " " + v + ("\t\t" + x.group(3) if x.group(3) else "")
        s2 = pat.sub(_rep, s, count=1)
    elif add_after:
        apat = re.compile(r"^(%s[^\S\n]*:.*)$" % re.escape(add_after), re.M)
        am = apat.search(s)
        if not am:
            return False
        line = "%-27s: %s%s" % (key, val, ("\t\t" + comment) if comment else "")
        s2 = s[:am.end()] + "\n" + line + s[am.end():]
    else:
        return False
    if s2 != s:
        open(path, "w", encoding="utf-8", newline="\n").write(s2)
    return True

ok, fail = [], []
def apply(path, key, val, **kw):
    (ok if setkey(path, key, val, **kw) else fail).append(key)

# ---- mmu.cfg -------------------------------------------------------------
#  🐛 БАГ ПРОФИЛЯ: happy_hare_version остаётся ПУСТЫМ -> Klipper не стартует
#     (ValueError: not enough values to unpack, mmu_machine.py)
apply(mmucfg, "happy_hare_version", "4.0.0")

#  0b) Spoolman: СВЯЗАТЬ Happy Hare с базой катушек (2026-09-25).
#     Апстримный дефолт spoolman_support=off -> HH и Spoolman работают ПО
#     ОТДЕЛЬНОСТИ и друг о друге не знают: в Mainsail гейты безликие
#     ("gate 0"), остаток пластика не списывается, а привязка RFID-метка ->
#     катушка живёт только в памяти и теряется при первом же рестарте.
#     push = принтер источник истины: раскладка по гейтам уходит В базу
#     (pull тянул бы наоборот - это для нескольких принтеров на одной базе).
#     Требует [spoolman] в moonraker.conf - его ставит шаг установки Spoolman.
#     spoolman_nfc_auto_create=1: срабатывает ТОЛЬКО когда UID незнаком И на
#     метке есть метаданные (материал/цвет) - т.е. на фирменных тегах Bambu/
#     Creality/OpenTag. Ручной сценарий не меняется: у чистой метки лишь UID
#     (mmu_controller.py:4007 "metadata ... None for UID-only readers"), катушку
#     всё равно заводят руками. Ничего не отнимает, но избавляет от ручного
#     ввода параметров, если попадётся фирменный пруток.
apply(mmucfg, "spoolman_support", "push")
apply(mmucfg, "spoolman_nfc_auto_create", "1")

# ---- mmu_parameters_box0.cfg -------------------------------------------
#  1) extruder_homing_max 100 -> 1500. Участок хаб->голова ~760мм; дефолт 100
#     обрывал homing, а с ним и автокалибровку боудена.
apply(mparam, "extruder_homing_max", 1500)

#  2) gate_preload_endstop: пусто = наследовать gate_homing_endstop (хаб) ->
#     стоп ПО ДАТЧИКУ. С 'none' preload шёл СЛЕПЫМ фиксированным ходом:
#     "filament presence was not verified", гейт '■?■'.
#     ✅ Закрыто нашим PR #1202 — на ветке development профиль ставит это сам.
#     Строку НЕ УДАЛЯЕМ: она нужна при установке с v4 (там ещё старое значение),
#     а на development просто перезаписывает тем же значением (apply идемпотентен).
apply(mparam, "gate_preload_endstop", "")

#  3) gate_preload_homing_max 1500: реальный путь pre-gate->хаб ~1130-1148мм
#     (6 прогонов). С дефолтом 200 пруток вставал ровно на 200.0 и не доходил.
#     ✅ Закрыто нашим PR #1202 (см. пункт 2 — то же про v4 vs development).
apply(mparam, "gate_preload_homing_max", 1500)

#  4) СКОРОСТИ (референс bb_ref рабочей машины): дефолтные 50/80 вдвое медленнее.
apply(mparam, "gear_homing_speed", 120)
apply(mparam, "gear_unload_speed", 120)
apply(mparam, "gear_short_move_accel", 600)

#  5) sync_gear_current НЕ ЗАДАЁМ — на нашем железе это МЁРТВАЯ настройка.
#     У моторов гейтов QIDI Box НЕТ TMC-драйверов (ставим CHOICE_GEAR_TMC_NONE),
#     ток задан аппаратно. `_adjust_gear_current` (mmu_filament_movement.py:3986)
#     выходит сразу: `if drive.tmc_obj() is None: return current_percent`.
#     В mmu.log на каждом старте: "TMC driver not found for gear stepper ...
#     cannot use current reduction".
#     Раньше тут стояло 70% с комментарием «грел мотор бокса без пользы» —
#     эффект был приписан ошибочно (правка родом с форка Bunny-Box, где
#     драйверы были). Не возвращать.

#  6) ★ toolhead_post_load_tension_adjust 1 -> 0. ОБЯЗАТЕЛЬНО.
#     Штатный код сразу после загрузки РАЗРЯЖАЕТ буфер откатом, съедая зарядку.
#     У буфера Q2 нейтрали нет (один концевик), искать её нечего.
apply(mparam, "toolhead_post_load_tension_adjust", 0)

#  7) СУШИЛКА: дефолт HUMIDITY 25 рвёт цикл за ~20 мин (датчик меряет ВОЗДУХ,
#     а не пластик) -> 10. heater_rotate_interval профиль не генерит вовсе:
#     без проворота PETG успевает подсесть на роликах.
apply(mparam, "heater_default_dry_humidity", 10)
apply(mparam, "heater_rotate_interval", 2,
      add_after="heater_vent_interval",
      comment="# Интервал проворота катушек при сушке (мин)")

# ---- mmu_hardware_box0.cfg ---------------------------------------------
#  8) filament_heater: ИМЯ ЗАДАЁМ ЯВНО, не оставляем на усмотрение профиля.
#     Раньше профиль писал сюда пусто (сушка включена, нагреватель ни к чему не
#     привязан, молча не работает) - закрыто нашим PR #1200, теперь апстрим сам
#     подставляет дефолт "$(UNIT_NAME)_heater" (= box0_heater при UNIT_NAME=box0).
#     Но полагаться на дефолт нельзя: он меняется вместе с UNIT_NAME и версией
#     профиля. Имя должно совпадать с секцией [heater_generic ...] из
#     q2_box_extras.cfg, которую генерит ЭТОТ скрипт (см. блок ниже), иначе
#     Klipper не стартует: "Object 'heater_box0' could not be loaded".
apply(mhw, "filament_heater", HEATER_NAME)

# --- NFC/RFID: два ридера бокса (отправлено в апстрим как PR #1230) ---------
#  В боксе стоят два FM1780 (Fudan) на SPI2, по одному на пару гейтов:
#  CS PC6 = гейты 0/1, CS PC7 = гейты 2/3. Они программно совместимы с
#  MFRC522, поэтому работает штатный драйвер rc522.
#
#  🚨 NRSTPD заведён на PB12. Драйвер rc522 делает ТОЛЬКО программный сброс по
#  SPI, поэтому без подъёма этой линии чипы остаются в сбросе и все регистры
#  читаются как 0xFF. При этом init рапортует успех (проверка tx & 0x03 на
#  0xFF проходит) - молчание выглядит как рабочий ридер. Проверять VersionReg:
#  0xA1 = FM1780 отвечает, 0xFF = молчит.
#
#  Секции кладём в хвост mmu_hardware, в зону "EXCLUDE FROM CONFIG BUILDER" -
#  её переустановка HH не перезаписывает.
NFC_SECTIONS = """
[output_pin _%(unit)s_nfc_rst]
pin: %(mcu)s:PB12
value: 1
shutdown_value: 1

[mmu_nfc_reader %(name01)s]
reader_type           : rc522
cs_pin                : %(mcu)s:PC6
spi_bus               : spi2_PB14_PB15_PB13
spi_speed             : 1000000
rx_gain               : 48
debug                 : 0

[mmu_nfc_reader %(name23)s]
reader_type           : rc522
cs_pin                : %(mcu)s:PC7
spi_bus               : spi2_PB14_PB15_PB13
spi_speed             : 1000000
rx_gain               : 48
debug                 : 0
""" % {"unit": "box0", "mcu": "box0", "name01": "box0_nfc01", "name23": "box0_nfc23"}

_h = open(mhw, encoding="utf-8").read()
# * 2026-09-24: ПРОФИЛЬ ИЗ development УЖЕ ОБЪЯВЛЯЕТ РИДЕРЫ САМ (наш PR #1230
#   смёржен), но под именами $(UNIT_NAME)_nfc01/_nfc23 = box0_*. На ветке v4
#   их не было и имена задавали мы (box0_*). Поэтому имена берём ИЗ ФАКТА:
#   что реально объявлено в конфиге, то и пишем в nfc_readers. Иначе Klipper
#   падает "MMU NFC reader section [mmu_nfc_reader box0_nfc01] not found!".
_declared = re.findall(r"^\[mmu_nfc_reader\s+(\S+)\]", _h, re.M)
if not _declared:
    open(mhw, "w", encoding="utf-8", newline=chr(10)).write(_h.rstrip() + chr(10) + NFC_SECTIONS)
    ok.append("nfc_readers(секции)")
    _declared = ["box0_nfc01", "box0_nfc23"]
_n01 = next((n for n in _declared if n.endswith("nfc01")), _declared[0])
_n23 = next((n for n in _declared if n.endswith("nfc23")), _declared[-1])
NFC_LIST = "%s, %s, %s, %s" % (_n01, _n01, _n23, _n23)

# Нормализуем имя из профиля HH и держим NRSTPD высоко.
_h2 = open(mhw, encoding="utf-8").read()
_pat = r"^\[output_pin\s+_?box0[_]nfc[_]rst\]\n((?:(?!^\[).*\n)*)"
_m = re.search(_pat, _h2, re.M)
if _m:
    _pin = re.search(r"^pin:\s*(\S+)", _m.group(1), re.M)
    if _pin:
        _new = ("[output_pin _box0_nfc_rst]\n"
                + "pin: " + _pin.group(1) + "\nvalue: 1\nshutdown_value: 1\n\n")
        open(mhw, "w", encoding="utf-8", newline="\n").write(
            _h2[:_m.start()] + _new + _h2[_m.end():])
        ok.append("_box0_nfc_rst")

#  Имя ридера НА КАЖДЫЙ гейт: секции [mmu_nfc_reader ...] создаёт сам HH и
#  только для имён, перечисленных здесь. Без этой строки Klipper не стартует:
#  "Section 'mmu_nfc_reader ...' is not a valid config section".
apply(mhw, "nfc_readers", NFC_LIST,
      add_after="filament_heater",
      comment="# Один чип на пару гейтов, поэтому имя повторяется")

#  Метка едет НА КАТУШКЕ, поэтому gear-мотор должен прокрутить её мимо антенны;
#  полный оборот полупустой катушки ~480мм. Гейт паркуется на 80мм ПОЗАДИ хаба,
#  так что вперёд можно совсем немного.
#  ⚠️ На дефолтных скоростях (50) метка ПРОСКАКИВАЕТ мимо ридера при торможении
#  ("tag likely moved past the reader during deceleration") - ловится только на
#  наших рабочих 120. Проверено на железе 2026-09-19.
apply(mparam, "nfc_gate_jog_scan_window", "-480, 60")
apply(mparam, "nfc_preload_jog_scan_window", "-480, 60")
apply(mparam, "nfc_gate_clear_distance", -70)
apply(mparam, "nfc_preload_clear_distance", -70)
#  Один ридер на пару гейтов -> катушка соседа может лежать в том же поле.
apply(mparam, "nfc_neighbor_check", 1)

print("MMU-параметры v4: применено %d (%s)" % (len(ok), ", ".join(ok)))
if fail:
    # Ненулевой код: промах ключа = конфиг v4 изменился, установка НЕ настроена
    # как надо. Молчать здесь нельзя - это тихая порча (например,
    # toolhead_post_load_tension_adjust остался 1 -> буфер разряжается).
    sys.stderr.write("НЕ НАЙДЕНЫ (формат конфига изменился?): %s" % ", ".join(fail) + chr(10))
    sys.exit(9)
PYPARAM
    # код 9 = какой-то ключ не найден -> конфиг v4 изменился, установка НЕ настроена
    [ $? -eq 0 ] || die "правка MMU-параметров не удалась: часть ключей не найдена (см. вывод выше)"

    #  9) i2c_bus 'i2c2_PB10_PB11' на плате бокса НЕ СУЩЕСТВУЕТ
    #     ✅ Закрыто нашим PR #1199 — development генерит software-пины сам.
    #     Блок оставлен для установки с v4; на development условие grep не
    #     сработает (строки i2c_bus уже нет) и блок просто пропустится.
    #     -> "Unknown i2c_bus". Нужен software i2c (аппаратный роняет MCU при сбое AHT).
    #     Строка i2c_bus ЗАМЕНЯЕТСЯ на пару software-пинов (не дополняется).
    if grep -qE '^i2c_bus\s*:\s*i2c2_PB10_PB11' "$MHW" 2>/dev/null; then
        sed -i 's|^i2c_bus\s*:\s*i2c2_PB10_PB11.*|i2c_software_scl_pin  : box0:PA8\ni2c_software_sda_pin  : box0:PC9|' "$MHW"
        info "  i2c: аппаратная шина -> software (box0:PA8/PC9)"
    fi

    # ---- MMU_CUT_TIP_VARS: геометрия реза + последовательность выгрузки -------
    # Правится mmu_macro_vars.cfg (НЕ mmu_parameters.cfg!)
    MVARS2="$CFG/mmu/base/mmu_macro_vars.cfg"
    if [ -f "$MVARS2" ]; then
        python3 - "$MVARS2" <<'PYCUT'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
orig = s

# ★ ПОЧЕМУ ПЕРЕПИСАНО ПОД v4: прежняя версия искала значение как [^;\n]+ —
#   то есть НЕПУСТОЕ. В v4 наши хуки в дефолте пустые (""), и правка молча
#   не срабатывала. Здесь значение может быть пустым, а поиск блока не зависит
#   от того, идёт ли следом другой [gcode_macro] (последний блок в файле тоже ловится).
def setv(block, key, val):
    global s
    m = re.search(r"\[gcode_macro %s\].*?(?=\n\[gcode_macro |\Z)" % re.escape(block), s, re.S)
    if not m:
        missing.append("%s/%s (нет блока)" % (block, key)); return
    blk = m.group(0)
    pat = re.compile(r"^(variable_%s[^\S\n]*:[^\S\n]*)([^;#\n]*)([;#][^\n]*)?$" % re.escape(key), re.M)
    if not pat.search(blk):
        missing.append("%s/%s" % (block, key)); return
    blk = pat.sub(lambda x: x.group(1).rstrip() + " " + val + ("\t" + x.group(3) if x.group(3) else ""), blk, count=1)
    s = s[:m.start()] + blk + s[m.end():]
    done.append(key)

done, missing = [], []

# =========================================================================
# ★ ЧТО ПРОФИЛЬ АВТОРА v4 УЖЕ ЗАДАЁТ ВЕРНО — НЕ ТРОГАЕМ (сверено с чистой
#   установкой 2026-09-07): pin_loc_xy 15,0.5 / retract_length 15 /
#   simple_tip_forming False / pushback_length 0 / auto_home False.
#   В v3 всё это правилось руками — в v4 уже не нужно.
# =========================================================================

# --- РЕЗАК: скорость движений экструдера в cut_tip. Дефолт 25 мм/с давал
#     ~0.6с "паузы" у ножа; 45 сокращает до ~0.35с. Прямой привод держит.
setv("_MMU_CUT_TIP_VARS", "extruder_move_speed", "45")

# --- ХУКИ (в v4 пустые; на живой машине тоже пусты — ПОТЕРЯНЫ при переходе с v3)
#     Продувка нового цвета над мусоркой после загрузки.
setv("_MMU_SEQUENCE_VARS", "user_post_load_extension", "'MMU_TOOLCHANGE_PURGE'")
#     Перед выгрузкой: если слот пуст, а хвост в тракте — продавить в корзину,
#     затем штатный MMU_PRE_UNLOAD_CHECK (он вызывается ВНУТРИ хука).
setv("_MMU_SEQUENCE_VARS", "user_pre_unload_extension", "'MMU_PRE_UNLOAD_HOOK'")
#     Объезд по осям вместо диагонали: HH паркуется одной "G1 X Y" -> голова
#     идёт ПО ДИАГОНАЛИ и задевает корпус у корзины. MMU_PARK_MOVE разводит по осям.
setv("_MMU_SEQUENCE_VARS", "user_park_move_macro", "'MMU_PARK_MOVE'")

# --- ПОСЛЕДОВАТЕЛЬНОСТЬ (сток: CUT_FILAMENT -> MOVE_TO_TRASH -> UNLOAD)
#     pre_unload_position = -999 (НЕ двигаться): переезд к ножу делает
#     MMU_PRE_UNLOAD_CHECK и ТОЛЬКО если в тракте есть пруток. Иначе на старте
#     с пустым трактом голова ехала резать впустую.
setv("_MMU_SEQUENCE_VARS", "pre_unload_position", "-999, -999, 0")
#     ПОСЛЕ реза — на мусорку, вытяжка обрезка ТАМ (сток MOVE_TO_TRASH X85 Y287.5)
setv("_MMU_SEQUENCE_VARS", "post_form_tip_position", "85, 287.5, 0")
#     pre_load: НЕ двигаться — голова уже в корзине после post_form_tip,
#     иначе HH паркуется в ту же точку ДВАЖДЫ (вылет из корзины и заезд снова).
setv("_MMU_SEQUENCE_VARS", "pre_load_position", "-999, -999, 0")

# --- ПАРКОВКИ. Дефолты v4: -999,-999 = "остаться на месте" -> голова паркуется
#     НАД ДЕТАЛЬЮ и делает z-hop туда-обратно; park_pause/complete = 50,50 (угол).
# ★ z_hop=1 (3-е число): подъём на 1мм НАД ТЕКУЩИМ СЛОЕМ на всю смену.
#   Штатный _MMU_PARK держит эту высоту (min_lifted_z) и опускает на возврате.
#   Без него на детали выше 3мм голова шла СКВОЗЬ модель (проверено печатью).
# ★ park_toolchange -> ЗОНА НОЖА (15, 0.5): первая парковка сразу приезжает
#   куда надо, иначе крюк мусорка->нож (~3с на каждую смену).
setv("_MMU_SEQUENCE_VARS", "park_toolchange", "15, 0.5, 1, 0, 1")
setv("_MMU_SEQUENCE_VARS", "park_runout",     "85, 287.5, 1, 0, 1")

# ★ safe_margin_xy = 0,0 (2026-09-23, подтверждено на железе + автором HH).
#   Апстримный дефолт "30, 30" рассчитан на Blobifier. У нас его нет, и margin
#   давал ЛИШНИЙ отъезд после реза (строка "back up safe margin" в
#   mmu_cut_tip.cfg). При 0,0 и подъезд к ножу, и выход отрабатывают корректно
#   — прогнано на печати. Автор апстрима подтвердил трактовку в PR #1228/#1244:
#   "0,0 means no safe clearance needed". Раньше это же лечил патч
#   fixes/hh_v4_cut_tip_single_retreat.py — он БОЛЬШЕ НЕ НУЖЕН и не вызывается.
setv("_MMU_CUT_TIP_VARS", "safe_margin_xy", "0, 0")
setv("_MMU_SEQUENCE_VARS", "park_pause",      "85, 287.5, 1, 5, 1")
setv("_MMU_SEQUENCE_VARS", "park_cancel",     "85, 287.5, 1, 5, 1")
setv("_MMU_SEQUENCE_VARS", "park_complete",   "85, 287.5, 0, 0, 1")
# возврат после смены в СЛЕДУЮЩУЮ точку печати, а не в предыдущую (меньше оозе)
setv("_MMU_SEQUENCE_VARS", "restore_xy_pos",  "'next'")

# --- check_gates: MMU_START_CHECK гоняет пруток в хаб и обратно на старте.
#     При одноцветной печати лишнее ~20-30с и износ тракта; загрузка initial
#     tool сама покажет, есть филамент или нет.
setv("_MMU_SOFTWARE_VARS", "check_gates", "False")

# --- Списки парковок. toolchange ОБЯЗАН остаться в enable_park_printing:
#     без него HH не пишет park_operation (mmu_sequence.cfg), и restore_xy_pos
#     'next' не работает (возврат идёт в 'last pos', а не на черновую башню).
#     * 2026-11-25: + 'unload' — иначе MMU_END выгружает и режет пруток НАД
#     моделью (~5 с стоянки, откат 13 мм на детали) и только потом уезжает.
#     С 'unload' голова сначала уходит в park_toolchange (нож, z-hop 1), как при смене.
m = re.search(r"^(variable_enable_park_printing[^\S\n]*:[^\S\n]*)(['\"])([^'\"]*)\2", s, re.M)
if m:
    s = s[:m.start()] + m.group(1) + m.group(2) + "toolchange,runout,load,unload,complete,pause,cancel" + m.group(2) + s[m.end():]
    done.append("enable_park_printing")
m = re.search(r"^(variable_enable_park_standalone[^\S\n]*:[^\S\n]*)(['\"])([^'\"]*)\2", s, re.M)
if m:
    # * 2026-09-23: 'load' УБРАН. С ним HH на КАЖДОЙ ручной загрузке уводил
    #   голову в park_toolchange (зона ножа 15, 0.5) и возвращал обратно —
    #   лишний перелёт из корзины к ножу и назад. park_toolchange ОДИН на
    #   toolchange|load|unload (mmu_sequence.cfg:106), отдельно для load не
    #   задаётся. Проверено на железе: загрузка стала БЕЗ движений головы.
    s = s[:m.start()] + m.group(1) + m.group(2) + "pause,cancel" + m.group(2) + s[m.end():]
    done.append("enable_park_standalone")

if s != orig:
    open(p, "w", encoding="utf-8", newline="\n").write(s)
print("mmu_macro_vars: применено %d (%s)" % (len(done), ", ".join(done)))
if missing:
    sys.stderr.write("НЕ НАЙДЕНЫ: %s" % ", ".join(missing) + chr(10))
    sys.exit(9)
PYCUT
        [ $? -eq 0 ] || die "правка mmu_macro_vars не удалась: часть переменных не найдена (см. вывод выше)"
        info "mmu_macro_vars: cutter (blade 15/0.5, retract 20, no tip forming) + unload order + parking"

        info "mmu_parameters: bb_ref (homing/eject:1500, gear 120, temp:260)"
        info "$M_MMU_PARAMS"
    fi

    # saved_variables.cfg ОБЯЗАН начинаться с [Variables] (HH пишет туда без заголовка)
    grep -q '^\[Variables\]' "$CFG/saved_variables.cfg" 2>/dev/null \
        || sed -i '1i [Variables]' "$CFG/saved_variables.cfg" 2>/dev/null || true

    # ★ save_variables: Klipper допускает ТОЛЬКО ОДИН [save_variables].
    #   У принтера свой блок (тензо-проба -> variables.cfg), у Happy Hare свой
    #   (-> mmu/mmu_vars.cfg). Два блока = Klipper не стартует.
    #   🚨 РАНЬШЕ здесь блок HH ОТКЛЮЧАЛСЯ — и HH падал с
    #   "Calibration settings file (mmu_vars.cfg) not found" (поймано на железе
    #   2026-09-08). Правильно: оставить ОДИН блок и указать ЕМУ файл HH,
    #   тогда и калибровки принтера, и калибровки MMU лягут в один файл.
    MVARS="$CFG/mmu/base/mmu_macro_vars.cfg"
    HHVARS="$HOME/printer_data/config/mmu/mmu_vars.cfg"
    if grep -qE "^\[save_variables\]" "$CFG/printer.cfg" 2>/dev/null; then
        # блок принтера есть -> его filename переводим на файл HH,
        # а дублирующий блок HH в macro_vars комментируем
        python3 - "$CFG/printer.cfg" "$HHVARS" <<'PYSV'
import io, re, sys
p, target = sys.argv[1], sys.argv[2]
NL = chr(10)
s = io.open(p, encoding="utf-8").read()
pat = re.compile("^(\\[save_variables\\]\\s*\\n)filename[^\\S\\n]*[:=][^\\n]*$", re.M)
new = pat.sub(lambda m: m.group(1) + "filename: " + target, s, count=1)
if new != s:
    io.open(p, "w", encoding="utf-8", newline=NL).write(new)
    print("  save_variables принтера -> " + target)
PYSV
        mkdir -p "$(dirname "$HHVARS")"
        [ -s "$HHVARS" ] || printf "[Variables]\n" > "$HHVARS"
        if [ -f "$MVARS" ] && grep -qE "^\[save_variables\]" "$MVARS"; then
            python3 - "$MVARS" <<'PYSV2'
import io, re, sys
p = sys.argv[1]
NL = chr(10)
s = io.open(p, encoding="utf-8").read()
pat = re.compile(r"^\\[save_variables\\]" + NL + "filename:.*$", re.M)
rep = ("# [save_variables] HH: дубль отключён, единый блок в printer.cfg" + NL +
       "#[save_variables]" + NL + "#filename: ~/printer_data/config/mmu/mmu_vars.cfg")
s = pat.sub(rep, s, count=1)
io.open(p, "w", encoding="utf-8", newline=NL).write(s)
PYSV2
        fi
        info "$M_SAVEVARS"
    fi

    # * 2026-09-25: ГАШЕНИЕ HH-ДУБЛЯ ВЫНЕСЕНО ИЗ УСЛОВИЯ.
    #   config_ready/printer.cfg (кладётся НИЖЕ по скрипту) теперь ВСЕГДА
    #   содержит [save_variables] — он и есть рабочий блок. Значит дубль в
    #   mmu_macro_vars.cfg надо гасить БЕЗУСЛОВНО, иначе при ВКЛЮЧЁННОМ боксе
    #   Klipper увидит две секции и упадёт ("Option ... already exists").
    #   Раньше гашение зависело от наличия секции в СОБРАННОМ printer.cfg,
    #   а его затирал config_ready -> без бокса секции не оставалось нигде,
    #   и BEEP/set_zoffset падали с "has no attribute save_variables".
    if [ -f "$MVARS" ] && grep -qE "^\[save_variables\]" "$MVARS"; then
        python3 - "$MVARS" <<'PYSV3'
import io, re, sys
p = sys.argv[1]
NL = chr(10)
s = io.open(p, encoding="utf-8").read()
pat = re.compile(r"^\[save_variables\]" + NL + "filename:.*$", re.M)
rep = ("# [save_variables] HH: дубль отключён, единый блок в printer.cfg" + NL +
       "#[save_variables]" + NL + "#filename: ~/printer_data/config/mmu/mmu_vars.cfg")
s2 = pat.sub(rep, s, count=1)
if s2 != s:
    io.open(p, "w", encoding="utf-8", newline=NL).write(s2)
    print("  save_variables: HH-дубль отключён (единый блок в printer.cfg)")
PYSV3
    fi
    mkdir -p "$(dirname "$HHVARS")"
    [ -s "$HHVARS" ] || printf "[Variables]
" > "$HHVARS"

    # (3.5) auto_home: ОТКЛЮЧИТЬ. Happy Hare своим _MMU_AUTO_HOME хомит XY перед
    # парковкой головы, а PRINT_START потом делает G28 ЕЩЁ раз. Плюс лишний
    # "G28 X Y" из slicer start-gcode -> получалось 4 полных прохода Y-X-Y
    # (24 строки "Run Current" в консоли) вместо одного.
    # PRINT_START хомит сам, поэтому автохоминг HH не нужен.
    # (Проверено: MMU_START_SETUP после фикса добавляет 0 хомингов.)
    if [ -f "$MVARS" ] && grep -qE '^variable_auto_home\s*:\s*True' "$MVARS"; then
        sed -i "s|^\(variable_auto_home\s*:\s*\)True.*|\1False\t\t; Q2: ОТКЛЮЧЕНО - PRINT_START уже делает G28 (иначе двойной хоминг XY)|" "$MVARS"
        info "$M_AUTOHOME_OFF"
    fi

    # (3.6) check_gates: ОТКЛЮЧИТЬ. MMU_START_CHECK гоняет пруток в хаб и обратно,
    # чтобы "проверить наличие филамента в гейте". При одноцветной печати это
    # лишняя операция на старте - загрузка initial tool сама покажет, есть филамент
    # или нет. Экономит ~20-30 с и лишний износ тракта.
    if [ -f "$MVARS" ] && grep -qE '^variable_check_gates\s*:\s*True' "$MVARS"; then
        sed -i "s|^\(variable_check_gates\s*:\s*\)True.*|\1False\t; Q2: ОТКЛЮЧЕНО - лишняя прогонка прутка в хаб при одноцветной печати|" "$MVARS"
        info "check_gates: OFF (removed redundant gate check at print start)"
    fi

    # (4) подставить реальный serial бокса + включить/выключить по факту шины.
    # box_toggle.sh auto: бокс на шине -> serial в mmu.cfg + секции ВКЛ;
    #                     бокса нет   -> секции ВЫКЛ (иначе Klipper падает на [mcu mmu]).
    "$KIT/box_toggle.sh" auto 2>&1 | sed 's/^/  /'
    # Промежуточный конфиг (собран из стокового) может не подняться на чужом стоке.
    # Не валим установку: ниже кладётся готовый config_ready/printer.cfg, его проверка - фатальная.
    restart_klipper_retry 3 120 \
        || warn "Klipper не поднялся на промежуточном конфиге - дальше кладётся готовый config_ready (см. $LOG и klippy.log)"
    info "state: $(kstate)"
fi
# ---------------------------------------------------------------------------
READY="$KIT/config_ready"
if [ -d "$READY" ]; then
    info "ready-made configs: copying the working printer snapshot"

    # Значения PID переносятся из стокового конфига этой машины.
    python3 "$KIT/render_heaters.py" "$STOCK" "$READY/q2_heaters_order.cfg" "$CFG/q2_heaters_order.cfg" \
        || die "не удалось собрать конфиг нагревателей"
    for f in printer.cfg gcode_macro.cfg q2_mmu_load_override.cfg; do
        [ -f "$READY/$f" ] || continue
        cp -f "$CFG/$f" "$CFG/$f.bak_before_ready" 2>/dev/null || true
        cp -f "$READY/$f" "$CFG/$f" && info "  $f"
    done

    # 🚨 ПОД v4 MMU-КОНФИГИ СЛЕПКОМ НЕ КЛАДЁМ.
    #    Проверено 2026-09-07 против ЧИСТОЙ установки v4:
    #      mmu_parameters: v3 = 146 ключей, v4 = 52  (больше половины параметров
    #                      переехало в общий mmu.cfg);
    #      mmu_hardware:   v3 = 126 ключей, v4 = 43  (LED/heater/сенсоры перестроены).
    #    Файл v3 поверх v4 = Klipper не стартует или молча теряет настройки.
    #    Вместо слепка эти файлы ГЕНЕРИТ установщик, а наши отличия наносит
    #    блок правок выше (сверен с рабочей машиной: 0 расхождений).
    #    Сами v3-файлы лежат в config_ready/_v3_only_NOT_FOR_V4/ как справочник.

    # аддон кнопок бокса: там MMU_EJECT FORCE=1 (выброс из бокса одним нажатием)
    # ★ КНОПКИ ВЫБРОСА ИЗ БОКСА (MMU_EJECT FORCE=1 одним нажатием).
    #   В v3 файл клался в mmu/addons/ и подхватывался маской. В v4 каталога
    #   addons БОЛЬШЕ НЕТ (сверено с железом), а mmu/optional/ подключается
    #   пофайлово. Поэтому кладём в mmu/ и добавляем явный include.
    if [ -f "$READY/mmu_eject_buttons.cfg" ] && [ -d "$CFG/mmu" ]; then
        cp -f "$CFG/mmu/mmu_eject_buttons.cfg" "$CFG/mmu/mmu_eject_buttons.cfg.bak_before_ready" 2>/dev/null || true
        cp -f "$READY/mmu_eject_buttons.cfg" "$CFG/mmu/mmu_eject_buttons.cfg" && info "  mmu/mmu_eject_buttons.cfg"
        grep -q "mmu/mmu_eject_buttons.cfg" "$CFG/printer.cfg" \
            || sed -i "/^\[include mmu\/optional\/client_macros.cfg\]/a [include mmu/mmu_eject_buttons.cfg]" "$CFG/printer.cfg" 2>/dev/null || true
    fi

    # * Perehvat MMU_LOAD otdelnym include (2026-09-24). Stavitsya RYADOM s
    #   mmu-inkludami, chtoby box_toggle.sh gasil ego vmeste s nimi: bez boksa
    #   komandy MMU_LOAD net i Klipper padaet "not found in gcode_macro rename".
    if [ -f "$CFG/q2_mmu_load_override.cfg" ]; then
        grep -q "q2_mmu_load_override.cfg" "$CFG/printer.cfg" \
            || sed -i "/^\[include mmu\/mmu_eject_buttons.cfg\]/a [include q2_mmu_load_override.cfg]" "$CFG/printer.cfg" 2>/dev/null || true
    fi

    if [ -f "$READY/mmu_klipperscreen.conf" ] && [ -d "$HOME/KlipperScreen" ]; then
        cp -f "$READY/mmu_klipperscreen.conf" "$CFG/mmu_klipperscreen.conf"             && info "  mmu_klipperscreen.conf"
    fi

    # ★ ФИКС без-бокса (2026-08-25): config_ready/printer.cfg снят С боксом (mmu-секции
    #   ВКЛ). Повторяем box_toggle.sh auto, чтобы привести конфиг к ШИНЕ - без бокса
    #   секции ВЫКЛючатся, иначе Klipper виснет на [mcu mmu]: Unable to connect.
    #   Восстанавливает инвариант версии ДО config_ready: box_toggle - ПОСЛЕДНИЙ
    #   перед рестартом (config_ready-блок его затирал → регрессия установки без бокса).
    "$KIT/box_toggle.sh" auto 2>&1 | sed 's/^/  /'

    restart_klipper_retry 3 120         || die "Klipper did not come up after ready-made configs (see $LOG and klippy.log)"
    info "ready-made configs applied, state: $(kstate)"
else
    warn "$M_NO_READY_DIR"
fi

# ★ box_toggle.sh auto — БЕЗУСЛОВНО, ПОСЛЕ config_ready (2026-09-25).
#   Раньше он вызывался ТОЛЬКО внутри блока Happy Hare, то есть при
#   [ $WITH_BOX = 1 ]. При установке БЕЗ БОКСА блок пропускался целиком,
#   и printer.cfg оставался с закомментированным [include mainsail.cfg]
#   (так он приходит из стокового конфига QIDI). Итог: Mainsail ругался
#     "gcode_macro pause/resume/cancel_print is not defined in config",
#   потому что PAUSE/RESUME/CANCEL нет НИ в mainsail.cfg (выключен), НИ в
#   mmu/optional/client_macros.cfg (выключен вместе с боксом).
#   box_toggle сам смотрит на шину: есть бокс -> секции ВКЛ + mainsail ВЫКЛ,
#   нет бокса -> секции ВЫКЛ + mainsail ВКЛ. Вызов идемпотентен.
if [ -x "$KIT/box_toggle.sh" ]; then
    "$KIT/box_toggle.sh" auto 2>&1 | sed 's/^/  /'
fi

# ★ Страховка: если timelapse поставить не удалось (нет сети), include в
#   printer.cfg уронит Klipper. Проверяем ПОСЛЕ config_ready — он кладёт
#   свой printer.cfg и затёр бы правку, сделанную раньше.
if [ -f "$CFG/printer.cfg" ] && grep -q '^\[include timelapse.cfg\]' "$CFG/printer.cfg" \
   && [ ! -f "$CFG/timelapse.cfg" ]; then
    warn "timelapse.cfg отсутствует — отключаю include, иначе Klipper не стартует"
    sed -i 's|^\[include timelapse.cfg\]|#[include timelapse.cfg]   # timelapse не установлен|' "$CFG/printer.cfg"
fi

# ------------------------------------- интерлок нагрева камеры по Z ---------
# Греть камеру (heater_generic chamber) можно ТОЛЬКО при Z 0..229. На Z ~230..256
# стол перекрывает сопло нагревателя камеры -> некорректная работа / локальный
# перегрев стола. Перехват SET_HEATER_TEMPERATURE в отдельном файле
# chamber_heat_guard.cfg + include в printer.cfg (идемпотентно, любой источник
# printer.cfg). Ставим ПОСЛЕ config_ready, чтобы printer.cfg был уже финальным.
if [ -f "$KIT/chamber_heat_guard.cfg" ]; then
    cp -f "$KIT/chamber_heat_guard.cfg" "$CFG/chamber_heat_guard.cfg" && info "  chamber_heat_guard.cfg"
    python3 "$KIT/add_chamber_guard.py" "$CFG/printer.cfg" || true
    restart_klipper_retry 3 120         || die "Klipper did not come up after chamber heat guard (see $LOG and klippy.log)"
    info "интерлок нагрева камеры применён, state: $(kstate)"
else
    warn "$M_CHAMBER_MISS"
fi

# ------------------------------------------------- тумблер бокса -----------
# Happy Hare стоит всегда, но бокс может быть не подключён. Klipper не умеет
# "необязательный" MCU: с [mcu mmu] и без платы на шине старт падает с
# "mcu 'mmu': Unable to connect". Поэтому:
#   * box_toggle.sh комментирует/раскомментирует mmu-секции в printer.cfg
#   * ExecStartPre перед каждым стартом Klipper приводит конфиг в соответствие
#     с шиной -> принтер поднимается и с боксом, и без него
#   * mmu-toggle.service даёт тумблер в Mainsail (Machine -> Service Control)
# ------------------------------------------- Настройки интерфейса Mainsail --
#  ЖИВУТ НЕ В КОНФИГАХ KLIPPER, а в БД Moonraker (namespace "mainsail").
#  Дефолты Mainsail неудобны для этого принтера:
#
#   1) displayCancelPrint = false -> кнопка "Отменить печать" видна ТОЛЬКО
#      когда печать НА ПАУЗЕ. Логика из исходников Mainsail:
#         displayCancelPrint ? ['paused','printing'] : ['paused']
#      То есть во время печати отменить нельзя, пока сперва не поставишь паузу.
#
#   2) панель "status" может отсутствовать в раскладке дашборда -> не видно
#      прогресса печати и кнопок Pause/Cancel вообще.
step "$M_STEP_MAINSAIL"
python3 - <<'PYEOF'
import json, urllib.request

API = "http://localhost:7125"

def get(key):
    try:
        with urllib.request.urlopen("%s/server/database/item?namespace=mainsail&key=%s" % (API, key), timeout=5) as r:
            return json.load(r)["result"]["value"]
    except Exception:
        return None

def post(key, value):
    body = json.dumps({"namespace": "mainsail", "key": key, "value": value}).encode()
    req = urllib.request.Request(API + "/server/database/item", data=body,
                                 headers={"Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=5) as r:
            json.load(r)
        return True
    except Exception as e:
        print("  !! не удалось записать %s: %s" % (key, e))
        return False

# 1) кнопка "Отменить печать" всегда видна
ui = get("uiSettings") or {}
if not (isinstance(ui, dict) and ui.get("displayCancelPrint") is True):
    if post("uiSettings.displayCancelPrint", True):
        print("  displayCancelPrint: ВКЛ (кнопка Cancel видна во время печати)")
else:
    print("  displayCancelPrint: (уже включён)")

# 2) панель status в раскладке дашборда
dash = get("dashboard")
if isinstance(dash, dict):
    changed = False
    for k, v in list(dash.items()):
        if not (k.startswith(("widescreenLayout", "tabletLayout", "mobileLayout")) and isinstance(v, list)):
            continue
        names = [p.get("name") for p in v if isinstance(p, dict)]
        if k.endswith("Layout1") and "status" not in names:
            v.insert(0, {"name": "status", "visible": True})
            changed = True
        for p in v:
            if isinstance(p, dict) and p.get("name") == "status" and not p.get("visible", True):
                p["visible"] = True
                changed = True
    if changed and post("dashboard", dash):
        print("  панель status: добавлена в дашборд")
    elif not changed:
        print("  панель status: (уже на месте)")
else:
    print("  dashboard: настроек нет (Mainsail создаст дефолтные - панель status там есть)")
PYEOF

# --------------------------------------------------- Автоопределение камеры --
#  ЗАЧЕМ:
#   * в дефолтном crowsnest.conf стоит device: /dev/video0 - номер плавает,
#     у UVC-камеры несколько нод (index0 = поток, index1 = метаданные);
#   * если камеры из конфига НЕТ на шине - падает ВЕСЬ crowsnest
#     (systemd ловит start-limit-hit);
#   * даже когда стрим работает, в Mainsail камеры НЕ ВИДНО, пока она не
#     зарегистрирована в Moonraker (/server/webcams) - на чистой установке пусто.
#  cam_autodetect.sh решает всё это и вызывается из ExecStartPre crowsnest
#  (по аналогии с box_toggle.sh auto у бокса).
if [ -f "$KIT/cam_autodetect.sh" ]; then
    step "$M_STEP_CAMERA"
    chmod +x "$KIT/cam_autodetect.sh"

    # drop-in, а НЕ правка юнита: юнит принадлежит crowsnest и перезапишется
    # при его обновлении.
    sudo mkdir -p /etc/systemd/system/crowsnest.service.d
    sudo tee /etc/systemd/system/crowsnest.service.d/10-cam-autodetect.conf >/dev/null <<EOF
[Service]
ExecStartPre=$KIT/cam_autodetect.sh auto
EOF
    sudo systemctl daemon-reload

    # прогнать сразу, чтобы камера подхватилась без ожидания рестарта
    "$KIT/cam_autodetect.sh" auto || true
    sudo systemctl restart crowsnest >/dev/null 2>&1 || true
    info "$M_CAM_OK"
fi

if [ -f "$KIT/box_toggle.sh" ]; then
    step "$M_STEP_TOGGLE"
    chmod +x "$KIT/box_toggle.sh"

    # 1) systemd-юнит -> появляется в Service Control
    if [ -f "$KIT/mmu-toggle.service" ]; then
        sed -e "s|@Q2_USER@|$(id -un)|g" -e "s|@Q2_KIT@|$KIT|g" "$KIT/mmu-toggle.service" |
            sudo tee /etc/systemd/system/mmu-toggle.service >/dev/null ||
            die "не удалось установить mmu-toggle.service"
        sudo systemctl daemon-reload
        sudo systemctl enable mmu-toggle >/dev/null 2>&1
        # ★ Не только enable, но и START: иначе mmu-секции остаются
        #   закомментированными, и в итоговой проверке MMU показывается как
        #   "не установлен", хотя Happy Hare стоит и бокс на шине.
        #   Klipper подхватит их при рестарте на шаге "Итоговая проверка".
        if box_on_bus; then
            sudo systemctl start mmu-toggle >/dev/null 2>&1
            info "$M_MMUTOGGLE_ON"
        else
            info "$M_MMUTOGGLE_OFF"
        fi
    fi

    # 2) разрешить сервис в Moonraker (иначе его не будет в списке)
    ASVC="$HOME/printer_data/moonraker.asvc"
    if [ -f "$ASVC" ] && ! grep -qx "mmu-toggle" "$ASVC"; then
        echo "mmu-toggle" >> "$ASVC"
        info "$M_ASVC_OK"
    fi

    # 3) ExecStartPre: авто-подстройка конфига под то, что на шине
    sudo mkdir -p /etc/systemd/system/klipper.service.d
    printf '[Service]\nExecStartPre=%s/box_toggle.sh auto\n' "$KIT" \
        | sudo tee /etc/systemd/system/klipper.service.d/20-box-auto.conf >/dev/null
    sudo systemctl daemon-reload
    info "$M_AUTOADJUST"

    sudo systemctl restart moonraker >/dev/null 2>&1
    sleep 5
fi


# -------------------------------------------------------- 6. KlipperScreen --
if [ $SKIP_STACK = 0 ] && [ $NO_SCREEN = 0 ]; then
    # 🚨 ОБНОВИТЬ ИНДЕКС APT ПЕРЕД УСТАНОВКОЙ ПАКЕТОВ (2026-09-24).
    #    Установщик KlipperScreen тянет X-сервер через apt. Индекс в образе
    #    MainsailOS от даты сборки (у нас 6 мая), а Debian пересобирает пакеты
    #    под security-фиксы и УДАЛЯЕТ старые версии с зеркала. Результат:
    #      Failed to fetch .../libxfont2_2.0.6-1+b3_arm64.deb  404  Not Found
    #      Installation of X-server dependencies failed -> KlipperScreen НЕ встал.
    #    (Проверено 2026-09-24: в репозитории уже 2.0.6-1+deb13u1, +b3 удалён.)
    #    Ошибку НЕ считаем фатальной: без сети apt-get update вернёт !=0, но
    #    установка должна идти дальше — остальные шаги работают офлайн.
    sudo apt-get update -qq >>"$LOG" 2>&1 || warn "apt-get update не прошёл — возможны 404 при установке пакетов"

    step "$M_STEP_KS"
    if [ $WITH_BOX = 1 ]; then
        KS_REPO="https://github.com/moggieuk/KlipperScreen-Happy-Hare-Edition.git"
    else
        KS_REPO="https://github.com/KlipperScreen/KlipperScreen.git"
    fi
    if [ ! -f "$HOME/KlipperScreen/scripts/KlipperScreen-install.sh" ]; then
        rm -rf "$HOME/KlipperScreen"
        # KlipperScreen ставится ТОЛЬКО из сети. Офлайн-снимок был отброшен:
        # без .git Moonraker не определяет ветку/remote/версию ("Failed to
        # detect git branch", версия "?"), а класть репозиторий с историей -
        # это +22МБ к комплекту ради строчки в Update Manager. К тому же
        # KlipperScreen всё равно тянет из сети pip-зависимости (~27МБ venv)
        # и apt-пакеты (xserver/cage/libmpv), так что офлайн тут недостижим.
        #
        # БЕЗ --depth 1: install_ks.sh зовёт git describe --tags и падает без тегов
        git_clone_progress "$KS_REPO" "$HOME/KlipperScreen" || die "$M_KS_CLONE_FAIL"
    fi
    [ -f "$HOME/KlipperScreen/scripts/KlipperScreen-install.sh" ] || die "$M_KS_NO_CLONE"

    # NetworkManager=n если уже активен, иначе скрипт БЕЗУСЛОВНО ребутнет RPi
    NM_ANS="n"; [ "$(systemctl is-active NetworkManager)" = "active" ] || NM_ANS="Y"
    ( cd "$HOME/KlipperScreen/scripts" && printf "Y\nX\n%s\n" "$NM_ANS" | ./KlipperScreen-install.sh ) 2>&1 | tail -8

    # -g 4 обязателен: без него меню настроится на 12 гейтов вместо 4
    # MMU-панель есть только в форке moggieuk и нужна только с боксом
    if [ $WITH_BOX = 1 ] && [ -d "$HOME/KlipperScreen/happy_hare" ]; then
        ( cd "$HOME/KlipperScreen/happy_hare" && TERM=xterm ./install_ks.sh -g 4 ) 2>&1 | tail -6
    fi
    sudo systemctl restart KlipperScreen 2>/dev/null
    info "KlipperScreen: $(systemctl is-active KlipperScreen)"
fi

# ------------------------------------------------------------- 7. Уборка ----
step "$M_STEP_CLEANUP"

# Примечание: раньше здесь был блок "if [ $WITH_BOX = 0 ]" - отключал mmu-включения
# и подключал mainsail.cfg для PAUSE/RESUME/CANCEL_PRINT. Удалён 2026-07-23: WITH_BOX
# всегда 1 (бокс ставится всегда), поэтому блок был мёртвым. Теперь этим полностью
# заведует box_toggle.sh через set_mainsail (auto/on/off) - см. секцию тумблера бокса.
"$KIT/cleanup_config.sh" --yes 2>&1 | tail -12

# ★ ЗАПРЕТ АВТООБНОВЛЕНИЯ KLIPPER.
# В ~/klipper внесены патчи (load_cell*.py - тензо-проба, mcu.py - THR на
# GPIO-UART, src/Kconfig+Makefile+usb_cdc_ep.h - GD32 USB для MAIN). Кнопка
# UPDATE в Mainsail делает git reset --hard и СНОСИТ их: Z-хоминг умрёт
# (физического концевика Z у Q2 нет), MAIN не поднимется по USB.
# Переводим канал в режим "только чтение" - обновлять вручную по 06-update.md.
# Moonraker ограничивается пинами из versions.env. Смена Klipper выполняется
# через q2_update.sh, который восстанавливает USB-патч и проверяет MCU.
# ===========================================================================
# SPOOLMAN — хранилище катушек. БЕЗ НЕГО ПРИВЯЗКА RFID-МЕТОК НЕ ХРАНИТСЯ:
# Happy Hare держит её только в памяти и теряет при первом же рестарте.
# Ставится ЧИСТЫМ (пустая база). Свои катушки восстанавливать отдельно:
#   бэкап ВНЕ комплекта: _backups_20260924/spoolman/restore.sh
#   (или подложить оттуда spoolman.db). Комплект = только чистая установка.
# [mmu_server] с update_spoolman_location пишет сам установщик HH
# (installer/moonraker_update.txt) — здесь только [spoolman] и сама установка.
# ===========================================================================
if [ ! -d "$HOME/Spoolman" ]; then
    info "Spoolman: установка"
    # 🚨 СТАВИМ ИЗ РЕЛИЗНОГО spoolman.zip, НЕ из git-клона.
    #    Проверено 2026-09-24: клон репозитория НЕ РАБОТАЕТ — веб-клиент в git
    #    не коммитится, и сервис падает в crashloop:
    #      RuntimeError: The web client has not been built: 'client_v2/build'
    #    Сборка требует `cd client_v2 && npm ci && npm run build`, а node/npm
    #    в MainsailOS НЕТ. В релизном архиве клиент уже собран (так же ставился
    #    Spoolman 0.26.1 на рабочей флешке).
    SP_URL=$(curl -fsSL https://api.github.com/repos/Donkie/Spoolman/releases/latest 2>/dev/null \
             | grep -o '"browser_download_url": *"[^"]*spoolman\.zip"' | head -1 | cut -d'"' -f4)
    [ -n "$SP_URL" ] || SP_URL="https://github.com/Donkie/Spoolman/releases/latest/download/spoolman.zip"
    mkdir -p "$HOME/Spoolman"
    if curl -fsSL "$SP_URL" -o /tmp/spoolman.zip 2>>"$LOG"; then
        # unzip НЕ гарантирован в чистом MainsailOS (в скрипте нет apt install),
        # поэтому запасной путь через python3 — он есть всегда (на нём Klipper).
        if command -v unzip >/dev/null 2>&1; then
            unzip -q -o /tmp/spoolman.zip -d "$HOME/Spoolman" 2>>"$LOG" \
                || warn "Spoolman: не распаковался (см. $LOG)"
        else
            python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" \
                /tmp/spoolman.zip "$HOME/Spoolman" 2>>"$LOG" \
                || warn "Spoolman: не распаковался через python (см. $LOG)"
            chmod +x "$HOME/Spoolman/scripts/"*.sh 2>/dev/null || true
        fi
        rm -f /tmp/spoolman.zip
    else
        warn "Spoolman: архив не скачался — RFID-метки будут теряться при рестарте"
    fi
    if [ -f "$HOME/Spoolman/scripts/install.sh" ]; then
        # Установщик ИНТЕРАКТИВНЫЙ (спрашивает про systemd-сервис), флага --yes
        # нет, читает обычным `read` из stdin -> кормим через пайп, иначе прогон
        # встаёт намертво (проверено 2026-09-24).
        ( cd "$HOME/Spoolman" && yes y | bash scripts/install.sh ) >>"$LOG" 2>&1 \
            || warn "Spoolman: install.sh vernul oshibku (sm. $LOG)"
    fi
else
    info "Spoolman: уже установлен"
fi

# .env: слушать по сети (иначе Moonraker с другого адреса не достучится)
if [ -f "$HOME/Spoolman/.env" ]; then
    grep -q '^SPOOLMAN_HOST=' "$HOME/Spoolman/.env"         || printf '%s
' 'SPOOLMAN_HOST=0.0.0.0' 'SPOOLMAN_PORT=7912' >> "$HOME/Spoolman/.env"
fi

systemctl is-enabled Spoolman >/dev/null 2>&1 || sudo systemctl enable Spoolman >/dev/null 2>&1 || true
sudo systemctl restart Spoolman >/dev/null 2>&1 || true

# секция [spoolman] в moonraker.conf (HH её НЕ пишет — только [mmu_server])
if [ -f "$CFG/moonraker.conf" ] && ! grep -q '^\[spoolman\]' "$CFG/moonraker.conf"; then
    printf '
%s
%s
%s
' '[spoolman]' 'server: http://localhost:7912' 'sync_rate: 5' >> "$CFG/moonraker.conf"
    info "  moonraker.conf: добавлена секция [spoolman]"
fi

MRC="$CFG/moonraker.conf"
python3 "$KIT/pin_moonraker.py" "$MRC" "$READY/moonraker.conf" "$HH_PIN" "$KLIPPER_PIN" \
    || die "не удалось записать пины Moonraker"

# ------------------------------------------------------------ 8. Проверка ---
step "$M_STEP_FINAL"

# ★ Рестарт Moonraker: он кэширует предупреждения с момента своего старта.
#   Если во время установки папки ещё не было (например, KlipperScreen
#   ставится позже), в Update Manager остаётся висеть
#   "Invalid path ... does not exist" и каскад "Unparsed config option",
#   хотя всё уже на месте. Рестарт их сбрасывает.
sudo systemctl restart moonraker >/dev/null 2>&1
sleep 10

restart_klipper_retry 3 150 \
    || die "$M_KLIPPER_3TRY"

echo ""
info "state          : $(kstate)"
info "$M_MCU_USB"; ls /dev/serial/by-id/ 2>/dev/null | sed 's/^/                 /'
curl -s "$API/printer/objects/query?mmu&load_cell_probe" 2>/dev/null | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)['result']['status']
except Exception:
    sys.exit()
m = d.get('mmu', {}); lc = d.get('load_cell_probe', {})
if m:
    print('  MMU (бокс)     : enabled=%s gates=%s' % (m.get('enabled'), m.get('num_gates')))
else:
    print('  MMU (бокс)     : не установлен (режим без бокса)')
print('  Тензо-проба    : %s (is_calibrated=%s)' % ('есть' if lc else 'НЕТ СЕКЦИИ!', lc.get('is_calibrated')))
"
for s in klipper moonraker KlipperScreen; do
    printf "  %-15s: %s / %s\n" "$s" "$(systemctl is-active $s 2>/dev/null)" "$(systemctl is-enabled $s 2>/dev/null)"
done

echo ""
echo "############################################################"
echo "#  $M_DONE $LOG"
echo "############################################################"
echo ""
echo "  $M_FIN_TITLE"
echo "  $M_FIN_NEED"
echo "  $M_FIN_WHY"
echo ""

# --- Интерактивное меню калибровки ---
# При --yes (автопрогон/тест) меню НЕ показываем, чтобы не висеть на вводе.
if [ $ASSUME_YES = 1 ]; then
    echo "$M_CAL_HDR"
    echo "$M_CAL_LC"
    echo ""
    exit 0
fi

# Функции калибровки
cal_bed(){ echo ""; echo "== Bed calibration (load cell probe) =="; "$KIT/calibrate_loadcell.sh"; }
cal_hint(){
    echo "$M_CAL_LATER"
    echo "$M_CAL_LC2"
}

# --- Меню калибровки ---
# ★ 2026-09-25: калибровка БОКСА убрана. Парковка идёт ПО ДАТЧИКАМ (концевики),
#   мотор длину не отсчитывает -> ошибка обнуляется на каждой точке. Паспортный
#   rotation_distance 13.6 промахивается на 0.16мм/100мм (0.16%), что на участках
#   2x1500 (потолок оборотов, не мера) роли не играет. gear_rotation_distances
#   остаются [-1,-1,-1,-1] = "брать из конфига". Боуден: энкодера нет, калибровать
#   нечем. Сам mmu_calibrate_all.sh ОСТАВЛЕН в комплекте — на случай иных шестерён.
echo "  $M_FIN_ASK"
echo "    1) $M_FIN_BED"
echo "    0) $M_FIN_EXIT"
printf "  $M_FIN_CHOICE_PRE[1/0, Enter = 1]: "
read -r sel </dev/tty || exit 1

case "${sel:-1}" in
    1)  cal_bed || exit $? ;;
    *)  echo "$M_EXIT"; cal_hint ;;
esac
echo ""
