#!/bin/bash
# =============================================================================
#  klipper_off_reset.sh — при ОСТАНОВКЕ Klipper гасит ВСЁ на платах.
#
#  ЗАЧЕМ: БП общий, при выключении ХОСТА силовое 24В на платах ОСТАЁТСЯ.
#  klippy по SIGTERM умирает без klippy:shutdown -> выходы MCU замирают на
#  последнем состоянии: свет горит, кулеры крутятся, нагреватели держат цель.
#  Обесточить нечем — управляемой линии питания (ps_on/реле) на плате НЕТ.
#
#  ДВА ШАГА:
#   1. LIGHTS_OUT — аккуратно гасит то, чем можно управлять командами:
#      свет, LED слотов, beeper, обдувы, extruder/bed, heater_generic
#      (heater_box0, chamber — их M104/M140 НЕ гасят!).
#   2. FIRMWARE_RESTART — сбрасывает MCU, пины уходят в дефолт (Hi-Z).
#      Этим гасится hotend_fan: он [heater_fan], прошивка MCU держит его по
#      температуре, НИКАКОЙ командой не выключается. Юзер: «кулер останется
#      крутиться, нужен рестарт для его отключения».
#
#  ★ ПОЧЕМУ FIRMWARE_RESTART ЗДЕСЬ БЕЗОПАСЕН (2026-08-20):
#    Он состоит из ДВУХ частей — сброс MCU и переконфигурация. При выключении
#    хоста klippy умирает сразу после первой: переконфигурировать некому.
#    Значит MCU остаются сброшенными, и `value: 1` для света НЕ применяется —
#    свет обратно не включится. Наблюдение юзера: «FIRMWARE_RESTART при
#    выключенном хосте же не поднимутся».
#
#  ★ ЧЕРЕЗ СОКЕТ KLIPPER, а не Moonraker: klipper.service НЕ зависит от
#    moonraker.service, при shutdown systemd глушит их ПАРАЛЛЕЛЬНО. Если
#    moonraker умрёт первым — curl на :7125 уйдёт в пустоту («не выключился свет»).
# =============================================================================
SOCK="$HOME/printer_data/comms/klippy.sock"
[ -S "$SOCK" ] || exit 0

send() {
    timeout 8 python3 - "$SOCK" "$1" <<'PYEOF' >/dev/null 2>&1
import socket, sys, json
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
s.settimeout(6)
s.connect(sys.argv[1])
s.sendall(json.dumps({"id": 1, "method": "gcode/script",
                      "params": {"script": sys.argv[2]}}).encode() + b"\x03")
try:
    s.recv(4096)
except Exception:
    pass
s.close()
PYEOF
}

# 1) погасить всё управляемое (нагреватели в первую очередь)
send "LIGHTS_OUT"
sleep 1

# 2) сбросить MCU — гасит hotend_fan и всё, что осталось на пинах
send "FIRMWARE_RESTART"

# дать сбросу долететь по USB (MAIN/BOX) и UART (THR) до того,
# как systemd убьёт klippy
sleep 2
exit 0
