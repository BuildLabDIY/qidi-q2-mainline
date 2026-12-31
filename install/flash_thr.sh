#!/bin/bash
# =============================================================================
#  flash_thr.sh — прошивка головы (THR) QIDI Q2 через UART, без ST-Link
#  Рабочая скорость приложения mainline для QIDI Q2: 500000 бод.
#
#  ИСПОЛЬЗОВАНИЕ:  ./flash_thr.sh <файл.bin>
#  ПРИМЕР:         ./flash_thr.sh ~/klipper_thr_500k.bin
# =============================================================================
#
#  ★★★ ПРАВИЛА, КОТОРЫЕ СТОИЛИ ПОЛДНЯ ОТЛАДКИ — НЕ НАРУШАТЬ ★★★
#
#  1) serial_com_dict + zlib_decompress ОБЯЗАТЕЛЬНЫ ПЕРЕД КАЖДЫМ reset.
#     Без свежего pull словаря reset не отрабатывает и hid-flash падает
#     на pkg_cnt:1 (no ok receive). Это была причина 8/8 провалов.
#
#  2) msgid ЗАВИСИТ ОТ ТЕКУЩЕЙ ПРОШИВКИ ГОЛОВЫ — брать всегда свежим:
#       СТОК     (KLP_MCU_THR_V2) -> raw=88  -> msgid=88  (положит., как есть)
#       MAINLINE (v0.13.x)        -> raw=-17 -> msgid=111 (коррекция 128+raw)
#     НЕ хардкодить 111 или 88.
#
#  3) "Unknown, pass... Timeout, break..." — ЭТО НОРМА И ПРИЗНАК УСПЕХА.
#     "Reset successfully!" — НЕ признак успеха, после него заливка часто НЕ идёт.
#     Успех детектить ТОЛЬКО по: pkg_cnt:N + "Done!" + БЕЗ "no ok receive".
#     НЕ детектить по "Finish" — он печатается и при ошибке тоже.
#
#  4) Бутлоадер всегда слушает 115200 (hid-flash сам это делает).
#     Baud в имени образа — это скорость ПРИЛОЖЕНИЯ, к бутлоадеру отношения не имеет.
#
#  5) НЕ трогать /boot/firmware/config.txt. Правка
#     dtoverlay=uart0,txd0_pin=14,rxd0_pin=15 УБИРАЕТ ошибку из dmesg,
#     но ЛОМАЕТ reset (3/3 успешных -> 0/5). Проверено и откачено.
#     cts_event_workaround вшит в драйвер PL011 и НЕ является причиной проблем.
#
#  6) USB-UART донгл НЕ ИСПОЛЬЗОВАТЬ. Запрет юзера.
#
#  7) Голова цела при любом провале handshake — заливка не начинается,
#     старое приложение остаётся. Power-cycle/cold-boot НЕ НУЖНЫ.
# =============================================================================

set -u
DEV=/dev/ttyAMA0
FW=${1:-}

if [ -z "$FW" ] || [ ! -f "$FW" ]; then
    echo "ОШИБКА: укажи файл прошивки.  Пример: $0 ~/klipper_thr_500k.bin"
    exit 1
fi

cd ~ || exit 1
echo "=== Прошивка THR: $FW ($(stat -c%s "$FW") байт) ==="

echo "--- [0/4] Останавливаю klipper (освобождаю порт) ---"
sudo systemctl stop klipper 2>/dev/null
sleep 2

echo "--- [1/4] Свежий pull словаря (ОБЯЗАТЕЛЬНО, п.1) ---"
./serial_com_dict "$DEV" 2>&1 | tail -1
./zlib_decompress  2>&1 | tail -1

if [ ! -s dict.json ]; then
    echo "!! dict.json пуст — голова молчит или уже в бутлоадере."
    echo "!! Пробую прямой hid-flash без reset..."
else
    echo "--- [2/4] Вычисляю msgid (п.2) ---"
    raw=$(./json_reader dict.json | awk -F": " "{print \$2}")
    if [ "$raw" -le 0 ] 2>/dev/null; then
        msgid=$((128 + raw)); echo "raw=$raw (отрицат.) -> msgid=128+($raw)=$msgid  [MAINLINE]"
    else
        msgid=$raw;           echo "raw=$raw (положит.) -> msgid=$msgid  [СТОК]"
    fi

    echo "--- [3/4] Мягкий вход в бутлоадер ---"
    echo "    (ждём Unknown/Timeout — это норма, см. п.3)"
    ./serial_com "$DEV" --cmd=$msgid 2>&1 | tail -2
    sleep 2
fi

echo "--- [4/4] hid-flash ---"
out=$(./hid-flash "$FW" "$DEV" 2>&1)
echo "$out" | grep -E "fileSize|pkg_cnt: [0-9]+|Done!|Sending <End>|no ok receive" | tail -8

# Детект успеха: ТОЛЬКО по "> Done!" (все страницы залиты).
# ⚠️ "no ok receive" на финальном <End> появляется ДАЖЕ при удачной прошивке
#    (голова не шлёт ACK на <End>, хотя флеш уже записан — см. mcu_update_tool:
#    порядок Done! -> Sending <End> -> no ok timeout(10s)). Поэтому "! no ok" из
#    критерия УБРАН — он ложно браковал удачные прошивки. Done! = флеш лёг.
if echo "$out" | grep -q "> Done!"; then
    echo
    echo ">>> ✅ ПРОШИТО УСПЕШНО"
    echo ">>> Проверь: ~/klippy-env/bin/python ~/klipper/klippy/console.py -b <baud> $DEV"
    echo ">>>   mainline -> 138 команд;  сток -> 124 команды (KLP_MCU_THR_V2)"
    exit 0
else
    echo
    echo ">>> ❌ НЕ ПРОШИЛОСЬ. Голова ЦЕЛА (заливка не начиналась)."
    echo ">>> Просто запусти скрипт ещё раз — handshake капризный, но не ломающий."
    exit 1
fi
