#!/bin/bash
# q2_update.sh — безопасное обновление запатченного Klipper на QIDI Q2.
#
# Что делает (всё автоматически):
#   1. Запоминает текущий рабочий коммит (точка отката).
#   2. git stash патчей -> git merge нового апстрима.
#   3. Накатывает патчи обратно, авто-разрешает известные конфликты
#      (CS1237 <-> ADS131M0X в src/Kconfig + импорты в load_cell_probe.py).
#   4. Применяет фикс cs1237 (get_status для нового bulk_sensor API).
#   5. Восстанавливает симлинки Happy Hare.
#   6. Если апстрим менял src/ (прошивку) -> пересобирает и перешивает MAIN+THR+BOX.
#   7. Запускает Klipper, проверяет ready + все 3 MCU. При провале -> АВТООТКАТ.
#
# Использование:
#   ./q2_update.sh            — обновить до последнего апстрима master
#   ./q2_update.sh --hh-pin    — установить HH_PIN из versions.env
#   ./q2_update.sh --klipper-pin — установить KLIPPER_PIN с USB-патчем Q2
#   ./q2_update.sh --check    — только показать на сколько отстали (не трогать)
#   ./q2_update.sh --rollback — откатить на последний сохранённый рабочий коммит
#
# Требует: комплект Q2_mainline_install рядом, ~/Qidi_Q2_Mainline_Klipper (источник патчей).

set -uo pipefail
KIT="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=versions.env
. "$KIT/versions.env" || exit 1
SELF="$KIT/q2_update.sh"          # абсолютный путь к себе (для автооткота — $0 ломался при cd в $KLIPPER)
KLIPPER="$HOME/klipper"
CFG="$HOME/printer_data/config"
MSREPO="$HOME/Qidi_Q2_Mainline_Klipper"
LASTGOOD="$HOME/klipper_last_good_commit"
LOG="$HOME/q2_update.log"
THR_DEV=/dev/ttyAMA0

# ★ ФИКСИРОВАННАЯ РАБОЧАЯ ТОЧКА: v0.13.0-712 (6d43f8b3d). ПОСЛЕДНЯЯ ДО того как апстрим
#   внёс `save_variables: Use threaded io` (-715), который ломает старт с Happy Hare
#   («Unable to save variable» → shutdown; коммит хостовый, но HH зовёт SAVE_VARIABLE до
#   готовности executor). На 2026-07-31 фикса в апстриме НЕТ. Пока не появится — это потолок.
SAFE712=6d43f8b3d

ts(){ date "+%H:%M:%S"; }
info(){ echo "  [$(ts)] $*" | tee -a "$LOG"; }
step(){ echo "" | tee -a "$LOG"; echo "== [$(ts)] $* ==" | tee -a "$LOG"; }
die(){ echo "" | tee -a "$LOG"; echo "!! ОШИБКА: $*" | tee -a "$LOG"; echo "!! Откат: ./q2_update.sh --rollback" | tee -a "$LOG"; exit 1; }

MODE="${1:-update}"

# (--check / --rollback / интерактивное меню обрабатываются НИЖЕ, после определения
#  всех функций — goto_version зависит от resolve_conflicts/flash_mcu_if_needed/restore_hh_symlinks.)

# ---------- вспомогательные ----------
restore_hh_symlinks(){
    # * HH v4: extras/mmu - это ДЕРЕВО каталогов (mmu/, mmu/commands/, mmu/unit/),
    #   и установщик кладёт СИМЛИНК НА КАЖДЫЙ ФАЙЛ, повторяя структуру.
    #   Прежняя версия делала один симлинк на каталог mmu - для v4 неверно.
    #   Здесь: зеркалим дерево каталогами, а файлы - симлинками.
    [ -d "$HOME/Happy-Hare/extras" ] || return 0
    local src="$HOME/Happy-Hare/extras" dst="$KLIPPER/klippy/extras"
    rm -rf "$dst/mmu"
    ( cd "$src" && find . -type d -mindepth 1 -exec mkdir -p "$dst/{}" \;
      find . -type f -name "*.py" -exec ln -sf "$src/{}" "$dst/{}" \; ) 2>/dev/null
}

resolve_conflicts(){
    # известные конфликты патча CS1237 с апстримом (ADS131M0X в тех же местах)
    python3 - <<'PY'
import re, sys
# src/Kconfig — объединить CS1237 + ADS131M0X (3 блока)
p="src/Kconfig"
try: s=open(p).read()
except: s=""
if "<<<<<<<" in s:
    s=s.replace("""<<<<<<< Updated upstream
config WANT_ADS131M0X
    bool
    depends on WANT_SPI
=======
config WANT_CS1237
    bool
    depends on HAVE_GPIO
>>>>>>> Stashed changes""","""config WANT_ADS131M0X
    bool
    depends on WANT_SPI
config WANT_CS1237
    bool
    depends on HAVE_GPIO""")
    s=s.replace("""<<<<<<< Updated upstream
        || WANT_HX71X || WANT_ADS1220 || WANT_ADS131M0X || WANT_LDC1612 || WANT_SENSOR_ANGLE
    default y
config WANT_TRIGGER_ANALOG
    bool
    depends on WANT_ADC || WANT_HX71X || WANT_ADS1220 || WANT_ADS131M0X || WANT_LDC1612
=======
        || WANT_HX71X || WANT_CS1237 || WANT_ADS1220 || WANT_LDC1612 || WANT_SENSOR_ANGLE
    default y
config WANT_TRIGGER_ANALOG
    bool
    depends on WANT_HX71X || WANT_CS1237 || WANT_ADS1220 || WANT_LDC1612
>>>>>>> Stashed changes""","""        || WANT_HX71X || WANT_CS1237 || WANT_ADS1220 || WANT_ADS131M0X || WANT_LDC1612 || WANT_SENSOR_ANGLE
    default y
config WANT_TRIGGER_ANALOG
    bool
    depends on WANT_ADC || WANT_HX71X || WANT_CS1237 || WANT_ADS1220 || WANT_ADS131M0X || WANT_LDC1612""")
    s=s.replace("""<<<<<<< Updated upstream
config WANT_ADS131M0X
    bool "Support ADS 131M02/M04 ADC chips"
    depends on WANT_SPI
=======
config WANT_CS1237
    bool "Support CS1237 ADC chip"
    depends on HAVE_GPIO
>>>>>>> Stashed changes""","""config WANT_ADS131M0X
    bool "Support ADS 131M02/M04 ADC chips"
    depends on WANT_SPI
config WANT_CS1237
    bool "Support CS1237 ADC chip"
    depends on HAVE_GPIO""")
    open(p,"w",newline="\n").write(s)

# load_cell_probe.py — импорты
p2="klippy/extras/load_cell_probe.py"
try: s2=open(p2).read()
except: s2=""
if "<<<<<<<" in s2:
    s2=s2.replace("""<<<<<<< Updated upstream
from . import hx71x
from . import ads1220
from . import ads131m0x
from . import probe, manual_probe, trigger_analog, load_cell
=======
from . import probe, trigger_analog, load_cell, hx71x, cs1237, ads1220
>>>>>>> Stashed changes""","""from . import hx71x
from . import ads1220
from . import ads131m0x
from . import cs1237
from . import probe, manual_probe, trigger_analog, load_cell""")
    open(p2,"w",newline="\n").write(s2)
PY
    # Помечаем разрешённые файлы как resolved (иначе git-индекс держит их UU,
    # даже если python убрал маркеры). git add снимает статус unmerged.
    for f in src/Kconfig klippy/extras/load_cell_probe.py; do
        [ -f "$f" ] && git add "$f" 2>/dev/null
    done
    # Проверяем по ОСТАТОЧНЫМ маркерам в ЛЮБЫХ unmerged-файлах (не по индексу):
    # если где-то ещё остались <<<<<<< / >>>>>>> — значит есть НЕизвестный конфликт.
    local leftover
    leftover=$(git diff --name-only --diff-filter=U 2>/dev/null)
    if [ -n "$leftover" ]; then
        # есть ещё unmerged — но вдруг это mmu-файлы (untracked HH, не конфликт патча)?
        for f in $leftover; do
            case "$f" in mmu/*|mmu_*) continue ;; esac
            # реальный неразрешённый конфликт — добиваем автоматом, если это наши файлы
            if grep -q '^<<<<<<<' "$f" 2>/dev/null; then
                return 1   # остались маркеры в неизвестном файле — нужны руки
            fi
            git add "$f" 2>/dev/null
        done
    fi
    return 0
}

flash_mcu_if_needed(){
    local old="$1" new="$2" force_flash="$3"
    local srcdiff
    srcdiff=$(git diff --name-only "$old".."$new" -- src/ 2>/dev/null | wc -l)
    if [ "$srcdiff" -eq 0 ] && [ "$force_flash" = 0 ]; then
        info "Исходники прошивки не изменились; MCU уже на этой сборке"
        return 0
    fi
    step "Пересобираю и прошиваю MCU (изменились исходники или USB-патч)"
    sudo systemctl stop klipper 2>/dev/null; sleep 1

    # MAIN — ретрай до 3 раз: первый flashtool -r часто уводит MAIN в DFU но не завершает
    # (тайминг со стока). При повторе 02-flash-mcu видит MAIN уже в DFU и дошивает напрямую.
    # Успех проверяем ПО BY-ID (MAIN вернулся как stm32f407xx), а не только по «downloaded».
    info "MAIN: сборка + прошивка (DFU, до 3 попыток)"
    cp "$MSREPO/klipper_patch/.main_mcu.config" .config || die "нет .main_mcu.config"
    # ★ 2026-09-28: флаг переименован STM32F4_GD32_USB_INIT_WORKAROUND -> STM32F4_GD32_USB
    #   (новый offline/q2_usb_only.patch). .main_mcu.config из репо Шейха несёт СТАРОЕ имя:
    #   без этой строки olddefconfig молча выкинет флаг и USB на MAIN НЕ ПОДНИМЕТСЯ.
    #   Старое имя не трогаем — оно нужно запасному пути через apply_patch.sh.
    grep -q '^CONFIG_STM32F4_GD32_USB=y' .config || echo 'CONFIG_STM32F4_GD32_USB=y' >> .config
    make olddefconfig >/dev/null 2>&1; make clean -s >/dev/null 2>&1
    make -j4 >/tmp/qu_main.log 2>&1 || die "сборка MAIN (см. /tmp/qu_main.log)"
    main_ok=0
    for a in 1 2 3; do
        "$KIT/02-flash-mcu.sh" main >/tmp/qu_mainf.log 2>&1
        sleep 3
        if ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 >/dev/null 2>&1; then
            main_ok=1; info "MAIN прошит (попытка $a, by-id stm32f407xx)"; break
        fi
        info "MAIN: попытка $a не подняла плату (в DFU?) — повтор дошьёт напрямую"
    done
    [ "$main_ok" = 1 ] || die "MAIN не прошился за 3 попытки (см. /tmp/qu_mainf.log). MAIN мог остаться в DFU — повторите ./q2_update.sh"

    # THR
    info "THR: сборка + прошивка (UART, до 6 попыток)"
    cp "$MSREPO/klipper_patch/.th_mcu.config" .config
    sed -i 's/^CONFIG_STM32_FLASH_START_2000=y/# CONFIG_STM32_FLASH_START_2000 is not set/' .config
    sed -i 's/^# CONFIG_STM32_FLASH_START_8000 is not set/CONFIG_STM32_FLASH_START_8000=y/' .config
    grep -q '^CONFIG_STM32_FLASH_START_8000=y' .config || echo 'CONFIG_STM32_FLASH_START_8000=y' >> .config
    make olddefconfig >/dev/null 2>&1; make clean -s >/dev/null 2>&1
    make -j4 >/tmp/qu_thr.log 2>&1 || die "сборка THR"
    cp out/klipper.bin "$HOME/klipper_thr_new.bin"
    local thr_ok=0
    for a in 1 2 3 4 5 6; do
        "$KIT/flash_thr.sh" "$HOME/klipper_thr_new.bin" >/tmp/qu_thrf.log 2>&1
        # THR часто не читается console.py — верификацию делаем klipper-handshake ниже.
        # Тут считаем успехом «ПРОШИТО УСПЕШНО» без «no ok receive».
        if grep -q 'ПРОШИТО УСПЕШНО' /tmp/qu_thrf.log; then thr_ok=1; info "THR: залито (попытка $a)"; break; fi
        info "THR: попытка $a не удалась, повтор"
    done
    [ "$thr_ok" = 1 ] || die "THR не прошился за 6 попыток (запустите ещё раз, голова цела)"

    # BOX (только если на шине)
    if ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 >/dev/null 2>&1 \
       || ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 >/dev/null 2>&1; then
        info "BOX: сборка + прошивка (COLOR BOOT)"
        cp "$KIT/.box_mcu.config" .config
        make olddefconfig >/dev/null 2>&1; make clean -s >/dev/null 2>&1
        make -j4 >/tmp/qu_box.log 2>&1 || die "сборка BOX"
        cp out/klipper.bin "$HOME/klipper_box_new.bin"
        "$KIT/flash_box.sh" "$HOME/klipper_box_new.bin" 2>&1 | grep -qi "ПРОШИТ УСПЕШНО" \
            || info "⚠️ BOX: flash_box не подтвердил успех — проверьте версию бокса вручную (console.py)"
    else
        info "BOX не на шине — пропускаю"
    fi
}

# ---------- ПЕРЕХОД НА ПРОИЗВОЛЬНЫЙ КОММИТ (ядро update/откат/меню) ----------
# goto_version <target_commit>: хост -> target + патчи + фикс cs1237 + симлинки HH +
# перешивка всех 3 MCU если src/ отличается. Универсально для вперёд и назад.
goto_version(){
    local TARGET="$1"
    cd "$KLIPPER" || die "нет $KLIPPER"
    : > "$LOG"
    local OLD; OLD=$(git rev-parse HEAD)
    echo "$OLD" > "$LASTGOOD"
    info "точка отката сохранена: $(git rev-parse --short "$OLD") ($(git describe --tags "$OLD" 2>/dev/null))"

    local TSHORT; TSHORT=$(git rev-parse --short "$TARGET" 2>/dev/null) || die "неизвестный коммит $TARGET"
    step "Переход $(git describe --tags "$OLD" 2>/dev/null) -> $(git describe --tags "$TARGET" 2>/dev/null)"

    local force_flash=0
    if [ "$TARGET" = "$KLIPPER_PIN" ]; then
        [ -f "$KIT/offline/q2_usb_only.patch" ] || die "нет обязательного USB-патча для KLIPPER_PIN"
        git apply --reverse --check "$KIT/offline/q2_usb_only.patch" 2>/dev/null || force_flash=1
    fi
    sudo systemctl stop klipper 2>/dev/null
    # Не трогаем чужие stash, если рабочее дерево уже чистое.
    local previous_stash saved_stash
    previous_stash=$(git rev-parse --verify -q refs/stash)
    git stash push -u -q -m "q2-goto-$(date +%H%M%S)" || die "git stash"
    saved_stash=$(git rev-parse --verify -q refs/stash)
    if ! git checkout -q "$TARGET" 2>/dev/null; then
        if [ "$previous_stash" != "$saved_stash" ]; then
            git stash pop -q 2>/dev/null || true
        fi
        die "не удалось перейти на $TSHORT"
    fi
    # на всякий случай встать на ветку master в этой точке (detached HEAD допустим)
    info "хост на $(git describe --tags 2>/dev/null)"

    step "Накатываю патчи + разрешаю конфликты"
    if [ "$previous_stash" != "$saved_stash" ]; then
        git stash pop || info "патчи восстановлены с замечаниями Git; проверяю конфликты"
    fi
    if ! resolve_conflicts; then
        die "НЕизвестные конфликты патча на $TSHORT — нужны руки (git status). Откат: $SELF --rollback"
    fi
    git add -A >/dev/null 2>&1
    if [ "$previous_stash" != "$saved_stash" ] &&
       [ "$(git rev-parse --verify -q refs/stash)" = "$saved_stash" ]; then
        git stash drop >/dev/null 2>&1 || true
    fi

    # ★ 2026-11-25: USB-патч из комплекта (= PR #7390) вместо того, что приехал из stash
    #   (старые установки несут прежний вариант: EP0 64 байта, udelay, TRSYNC 0.050).
    #   Если на целевом коммите новый патч не ложится — возвращаем файлы как были.
    if [ -f "$KIT/offline/q2_usb_only.patch" ]; then
        local USBF="src/stm32/usbotg.c src/stm32/Kconfig src/generic/usb_cdc_ep.h klippy/mcu.py"
        local USBT; USBT=$(mktemp -d)
        tar cf "$USBT/usb.tar" $USBF 2>/dev/null
        git restore --source="$TARGET" --staged --worktree -- $USBF 2>/dev/null ||
            die "не удалось восстановить исходные файлы USB-патча"
        if git apply --check "$KIT/offline/q2_usb_only.patch" 2>/dev/null; then
            git apply "$KIT/offline/q2_usb_only.patch" || die "не удалось применить GD32-USB"
            info "патч: GD32-USB из комплекта (PR #7390)"
        else
            tar xf "$USBT/usb.tar" || die "не удалось вернуть прежний USB-патч"
            if [ "$TARGET" = "$KLIPPER_PIN" ]; then
                rm -rf "$USBT"
                die "патч GD32-USB из комплекта не применился к KLIPPER_PIN"
            fi
            info "GD32-USB: патч комплекта не ложится на $TSHORT — оставлен прежний"
        fi
        rm -rf "$USBT"; git add -A >/dev/null 2>&1
    fi

    step "Фикс cs1237 + Q2 HH-патч + симлинки Happy Hare"
    [ -f "$KIT/fixes/cs1237.py" ] && cp "$KIT/fixes/cs1237.py" "$KLIPPER/klippy/extras/cs1237.py" && info "cs1237: фикс применён"
    # * Патчи Happy Hare v4 - идемпотентны, переприменяем после git pull HH.
    #   (Патч v3 hh_q2_multigear_eject.py убран в _v3_archive: в v4 монолит
    #    mmu.py разбит на модули, тот патч к нему не применяется.)
    [ -f "$KIT/fixes/hh_v4_q2_dryer.py" ] \
        && python3 "$KIT/fixes/hh_v4_q2_dryer.py" "$HOME/Happy-Hare" >/dev/null 2>&1 \
        && info "HH v4: патч сушилки применён"
    [ -f "$KIT/fixes/hh_v4_cut_tip_single_retreat.py" ] \
        && python3 "$KIT/fixes/hh_v4_cut_tip_single_retreat.py" "$HOME/printer_data/config" >/dev/null 2>&1 \
        && info "HH v4: второй отъезд после реза убран"
    restore_hh_symlinks
    info "симлинки HH: $(ls -la "$KLIPPER"/klippy/extras/ | grep -c '^l')"

    step "Прошивка MCU (если менялся src/ между $(git rev-parse --short "$OLD") и $TSHORT)"
    flash_mcu_if_needed "$OLD" "$TARGET" "$force_flash"

    step "Запуск Klipper + проверка"
    sudo systemctl restart klipper 2>/dev/null
    local ready=0 st=""
    for i in $(seq 1 18); do
        sleep 5
        st=$(curl -s --max-time 5 http://127.0.0.1:7125/printer/info 2>/dev/null \
             | python3 -c 'import sys,json;print(json.load(sys.stdin)["result"].get("state",""))' 2>/dev/null)
        [ "$st" = "ready" ] && { ready=1; break; }
        [ "$st" = "shutdown" ] && break
    done
    if [ "$ready" = 1 ]; then
        curl -s --max-time 8 "http://127.0.0.1:7125/machine/update/status?refresh=true" >/dev/null 2>&1
        echo "$TARGET" > "$LASTGOOD"
        step "✅ ГОТОВО — Klipper на $(git describe --tags 2>/dev/null), работает"
        curl -s --max-time 6 "http://127.0.0.1:7125/printer/objects/query?mcu&mcu%20THR&mcu%20box0" 2>/dev/null | python3 -c '
import sys,json
d=json.load(sys.stdin)["result"]["status"]
for k,v in d.items(): print("  %s: %s" % (k, v.get("mcu_version","?")[:30]))
' 2>/dev/null
        return 0
    else
        step "❌ Klipper НЕ поднялся (state=$st) — АВТООТКАТ на $(git rev-parse --short "$OLD")"
        [ "$OLD" != "$TARGET" ] && goto_version "$OLD" && die "переход на $TSHORT провалился, откатились на прошлый рабочий. Лог: ~/printer_data/logs/klippy.log"
        die "переход на $TSHORT провалился И автооткат тоже. Нужны руки."
    fi
}

update_hh_pin(){
    local hh="$HOME/Happy-Hare"
    [ -s "$hh/.mmu_config" ] || die "отсутствует .mmu_config; сначала выполните install-all.sh"
    git -C "$hh" diff --quiet HEAD -- || die "сохраните локальные изменения Happy Hare"
    step "Happy Hare -> $HH_PIN"
    git -C "$hh" fetch origin "$HH_PIN" >>"$LOG" 2>&1 || die "git fetch HH_PIN"
    git -C "$hh" checkout -B development "$HH_PIN" >>"$LOG" 2>&1 || die "git checkout HH_PIN"
    # -z отключает самообновление установщика, -s оставляет рестарт этому скрипту.
    (cd "$hh" && UNIT_NAME=box0 MCU_NAME=box0 ./install.sh -y -z -s) >>"$LOG" 2>&1 \
        || die "установщик Happy Hare, см. $LOG"
    restore_hh_symlinks || die "симлинки Happy Hare"
    # Установщик HH может заново создать секцию NFC и update_manager.
    local hardware="$CFG/mmu/base/mmu_hardware_box0.cfg"
    if [ -f "$hardware" ]; then
        sed -i 's/^\[output_pin box0[_]nfc[_]rst\]$/[output_pin _box0_nfc_rst]/' "$hardware" \
            || die "настройка NFC reset Happy Hare"
    fi
    python3 "$KIT/pin_moonraker.py" "$CFG/moonraker.conf" "$KIT/config_ready/moonraker.conf" \
        "$HH_PIN" "$KLIPPER_PIN" || die "пины Moonraker"
    sudo systemctl restart klipper moonraker || die "перезапуск Klipper и Moonraker"
    info "Happy Hare: $(git -C "$hh" rev-parse HEAD)"
}

update_klipper_pin(){
    git -C "$KLIPPER" fetch origin "$KLIPPER_PIN" >>"$LOG" 2>&1 ||
        git -C "$KLIPPER" cat-file -e "$KLIPPER_PIN^{commit}" 2>/dev/null ||
        die "не удалось получить KLIPPER_PIN"
    goto_version "$KLIPPER_PIN"
}

# ---------- СПИСОК ВЕРСИЙ (для меню) ----------
# describe_line <commit> <pointer>: "  N) v0.13.0-NNN  2026-07-30  краткое сообщение"
describe_line(){
    local c="$1" idx="$2" mark="${3:-}"
    local desc date msg
    desc=$(git describe --tags "$c" 2>/dev/null || git rev-parse --short "$c")
    date=$(git show -s --format='%cd' --date=short "$c" 2>/dev/null)
    msg=$(git show -s --format='%s' "$c" 2>/dev/null | cut -c1-48)
    printf "  %s) %-22s %s  %s%s\n" "$idx" "$desc" "$date" "$msg" "$mark"
}

# menu_update: [1]=SAFE712 фикс.рабочая + [2..5]=4 САМЫХ СВЕЖИХ с верхушки origin/master
menu_update(){
    cd "$KLIPPER" || return 1
    git fetch -q origin master 2>/dev/null || info "⚠️ git fetch не удался (офлайн?) — доступна только SAFE712"
    echo ""
    echo "=== ОБНОВИТЬ на версию: ==="
    describe_line "$SAFE712" 1 "   ★ФИКС.РАБОЧАЯ (рекоменд.)"
    # 4 САМЫХ СВЕЖИХ коммита апстрима (верхушка master, новейший первым = вариант 2)
    local fwd i=2
    fwd=$(git rev-list origin/master 2>/dev/null | head -4)
    if [ -z "$fwd" ]; then
        echo "     (origin/master недоступен — только SAFE712)"
    else
        for c in $fwd; do describe_line "$c" "$i"; i=$((i+1)); done
    fi
    echo "  0) отмена"
    echo "  ⚠️ варианты 2-5 = свежий апстрим, может содержать несовместимое с Happy Hare"
    echo "     (напр. save_variables threaded io -715+). Сомневаешься — бери [1] -712."
    printf "Выбор [1-5,0]: "
    read -r ch </dev/tty
    case "$ch" in
        1) goto_version "$SAFE712" ;;
        2|3|4|5)
            local sel; sel=$(echo "$fwd" | sed -n "$((ch-1))p")
            [ -n "$sel" ] && goto_version "$sel" || { echo "нет такого варианта"; exit 1; } ;;
        *) echo "отмена"; exit 0 ;;
    esac
}

# menu_rollback: 5 коммитов НАЗАД от текущего HEAD (git-история)
menu_rollback(){
    cd "$KLIPPER" || return 1
    echo ""
    echo "=== ОТКАТИТЬ на версию (назад от текущей): ==="
    local lastgood=""; [ -f "$LASTGOOD" ] && lastgood=$(cat "$LASTGOOD")
    local back i=1
    # 5 коммитов НАЗАД от текущего HEAD (HEAD~1 .. HEAD~5)
    back=$(git rev-list --max-count=5 HEAD~1 2>/dev/null)
    if [ -z "$back" ]; then echo "  (истории назад нет)"; exit 1; fi
    for c in $back; do
        local mark=""
        [ "$(git rev-parse "$c")" = "$(git rev-parse "$lastgood" 2>/dev/null)" ] && mark="   ←последняя рабочая"
        describe_line "$c" "$i" "$mark"; i=$((i+1))
    done
    echo "  0) отмена"
    printf "Выбор [1-5,0]: "
    read -r ch </dev/tty
    case "$ch" in
        1|2|3|4|5)
            local sel; sel=$(echo "$back" | sed -n "${ch}p")
            [ -n "$sel" ] && goto_version "$sel" || { echo "нет такого варианта"; exit 1; } ;;
        *) echo "отмена"; exit 0 ;;
    esac
}

case "$MODE" in
    --hh-pin) update_hh_pin; exit $? ;;
    --klipper-pin) update_klipper_pin; exit $? ;;
esac

# ---------- --check ----------
if [ "$MODE" = "--check" ]; then
    cd "$KLIPPER" || die "нет $KLIPPER"
    git fetch -q origin master 2>/dev/null
    behind=$(git rev-list --count HEAD..origin/master 2>/dev/null)
    echo "Текущий:  $(git describe --tags 2>/dev/null)"
    echo "Апстрим:  $(git rev-parse --short origin/master) (master)"
    echo "Отставание: $behind коммит(ов)"
    if [ "$behind" -gt 0 ]; then
        echo "src/ (прошивка MCU) будет затронута: $(git diff --name-only HEAD..origin/master -- src/ | wc -l) файл(ов)"
    fi
    exit 0
fi

# ---------- --rollback (на последнюю сохранённую рабочую точку, С перешивкой MCU) ----------
if [ "$MODE" = "--rollback" ]; then
    [ -f "$LASTGOOD" ] || die "нет точки отката ($LASTGOOD)"
    OLD=$(cat "$LASTGOOD")
    goto_version "$OLD"   # переход + патчи + фикс cs1237 + симлинки + ПЕРЕШИВКА MCU если src/ отличается
    exit $?
fi

# ---------- --safe / -712: сразу на фиксированную рабочую точку ----------
if [ "$MODE" = "--safe" ] || [ "$MODE" = "--712" ]; then
    goto_version "$SAFE712"
    exit $?
fi

# ---------- ИНТЕРАКТИВНОЕ МЕНЮ (запуск без аргументов) ----------
if [ "$MODE" = "update" ] && [ -t 0 ]; then
    echo "======================================================"
    echo "  Q2 UPDATE — текущая версия: $(cd "$KLIPPER" && git describe --tags 2>/dev/null)"
    echo "======================================================"
    echo "  [1] Обновить  (на новую или фикс.рабочую -712)"
    echo "  [2] Откатить  (на предыдущую версию)"
    echo "  [3] HH → HH_PIN (${HH_PIN:0:9})"
    echo "  [4] Klipper → KLIPPER_PIN (${KLIPPER_PIN:0:9})"
    echo "  [0] Выход"
    printf "Выбор [1/2/3/4/0]: "
    read -r top </dev/tty
    case "$top" in
        1) menu_update; exit $? ;;
        2) menu_rollback; exit $? ;;
        3) update_hh_pin; exit $? ;;
        4) update_klipper_pin; exit $? ;;
        *) echo "выход"; exit 0 ;;
    esac
fi

# ---------- НЕинтерактивный update (./q2_update.sh в пайпе/cron: на свежайший master) ----------
# Для автоматики. Интерактивно всё идёт через меню выше. goto_version сам делает точку
# отката, патчи, перешивку MCU и АВТООТКАТ при провале (свой, без бага $0).
cd "$KLIPPER" || die "нет $KLIPPER"
git fetch -q origin master 2>/dev/null || die "git fetch"
behind=$(git rev-list --count HEAD..origin/master 2>/dev/null)
if [ "$behind" -eq 0 ]; then
    echo "уже на последней версии апстрима — обновлять нечего."
    exit 0
fi
echo "отставание от апстрима: $behind коммит(ов). ⚠️ master может содержать несовместимое"
echo "   (напр. save_variables threaded io ломает старт с Happy Hare). Для рабочей точки: $SELF --safe"
goto_version "$(git rev-parse origin/master)"
exit $?
