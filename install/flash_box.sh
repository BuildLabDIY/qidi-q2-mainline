#!/bin/bash
# flash_box.sh - прошивка BOX (MMU) на Q2. Метод QIDI (mcu_update_BOX.sh):
#   serial_com --cmd=<reset> -> MKS COLOR BOOT -> hid-flash -> app стартует САМ.
#
# 🔑 КЛЮЧ: вход в бут ТОЛЬКО через serial_com --cmd, НЕ через flashtool.py -r!
#   flashtool -r гонит бокс в ST ROM DFU (0483:df11) = ТУПИК (app не стартует,
#   выход только leave[ВЕШАЕТ плату]/питание). serial_com оставляет в MKS COLOR
#   BOOT (0483:5740), откуда hid-flash <End> запускает app БЕЗ сброса питания.
#
# Использование: flash_box.sh <bin>
# Успех: печатает "BOX ПРОШИТ УСПЕШНО".
set -u
BIN="${1:-}"
[ -z "$BIN" ] && { echo "использование: $0 <bin>"; exit 1; }
[ -f "$BIN" ] || { echo "!! нет файла: $BIN"; exit 1; }

HOME_DIR="$HOME"
# бокс в рабочем режиме: сток QIDI_BOX_V2_* ИЛИ mainline stm32f401xc_*
box_klipper() { ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 \
                   /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1; }
box_colorboot() { ls /dev/serial/by-id/usb-*MKS_COLOR*BOOT*-if00 2>/dev/null | head -1; }

BOX=$(box_klipper)
[ -z "$BOX" ] && { echo "!! бокс не найден в рабочем режиме (не на шине как Klipper-MCU)"; exit 1; }
echo "  бокс: $(basename "$BOX")"

# klipper остановить, чтобы не мешал serial
sudo systemctl stop klipper 2>/dev/null; sleep 1
cd "$HOME_DIR" || exit 1

box_mainline() { ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1; }

# Один заход: свежий словарь -> reset в COLOR BOOT -> ТУГОЙ ловец (без sleep!) -> hid-flash.
# 🚨 БЕЗ sleep между reset и hid-flash: COLOR BOOT-окно короткое, если ждать -
# бокс уходит обратно в app раньше чем hid-flash пошлёт <start> (I/O error).
# Успех захода = pkg_cnt + Sending <End> без "no ok".
flash_box_once() {
    local B msgid CB out
    B=$(box_klipper)
    if [ -n "$B" ]; then
        "$HOME_DIR/serial_com_dict" "$B" >/dev/null 2>&1
        "$HOME_DIR/zlib_decompress" >/dev/null 2>&1
        msgid=$(python3 -c "import json;d=json.load(open('dict.json'));print([v for k,v in d['commands'].items() if k=='reset'][0])" 2>/dev/null)
        [ -z "$msgid" ] && { echo "   не получил reset msgid"; return 1; }
        [ "$msgid" -le 0 ] 2>/dev/null && msgid=$((128 + msgid))
        echo "   reset msgid=$msgid -> COLOR BOOT"
        "$HOME_DIR/serial_com" "$B" --cmd="$msgid" >/dev/null 2>&1
    fi
    # ТУГОЙ busy-loop БЕЗ sleep — ловим COLOR BOOT в момент появления
    CB=""
    local i
    for i in $(seq 1 400); do
        CB=$(box_colorboot)
        [ -n "$CB" ] && break
    done
    [ -z "$CB" ] && { echo "   COLOR BOOT не появился"; return 1; }
    out=$("$HOME_DIR/hid-flash" "$BIN" "$CB" 2>&1)
    echo "$out" | grep -qE 'pkg_cnt: [0-9]+' && echo "$out" | grep -q 'Sending <End>' && ! echo "$out" | grep -qi 'no ok'
}

# 🚨 РЕТРАЙ до 5 заходов: hid-flash <start> часто не успевает с 1 раза (COLOR BOOT-затык) - это НОРМА.
# После <End> MKS-бут отдаёт управление НЕ сразу - бокс проходит ЕЩЁ цикл COLOR BOOT (~15-40с)
# и лишь потом стартует новый app. Ждём ИМЕННО stm32f401xc (mainline), НЕ QIDI_BOX_V2 (иначе ложный успех).
# ⚠️ УСПЕХ — ТОЛЬКО по by-id (бокс стал stm32f401xc), НЕЗАВИСИМО от вывода hid-flash:
# hid-flash при боксе капризен, grep-критерий может не совпасть, ХОТЯ прошивка легла.
# Поэтому после КАЖДОГО захода проверяем by-id, не только при "успешном" flash_box_once.
ok=0
for att in 1 2 3 4 5; do
    echo "-- заход $att --"
    flash_box_once || true
    for j in $(seq 1 30); do
        sleep 2
        [ -n "$(box_mainline)" ] && { ok=1; break; }
    done
    [ "$ok" = 1 ] && { echo "BOX ПРОШИТ УСПЕШНО на mainline (by-id stm32f401xc, без сброса питания)"; exit 0; }
    echo "   повтор (COLOR BOOT-затык - норма для бокса)"; sleep 1
done

echo "!! бокс не прошился на mainline за 5 заходов."
echo "   На шине: $(ls /dev/serial/by-id/ 2>/dev/null | grep -iE 'BOX|f401' | sed 's|.*/||' | tr '\n' ' ')"
echo "   Запустите ещё раз (бокс цел). Проверка: console.py <port> | grep Loaded (mainline=v0.13, сток=KLP_MCU_MKS)"
exit 6
