#!/bin/bash
# 99-revert-to-stock.sh — откат MAIN и THR на стоковую прошивку QIDI (без ST-Link).
# Запускать НА RPi. Нужны стоковые бинари в ~/stock_fw/ (QD_Q2_MCU, QD_Q2_THR) и UART-тулзы в ~/.
#
#   ./99-revert-to-stock.sh main    — MAIN → сток (USB DFU)
#   ./99-revert-to-stock.sh thr     — THR  → сток (UART hid-flash, до 8 попыток)
#   ./99-revert-to-stock.sh box     — BOX  → сток (serial_com→COLOR BOOT→hid-flash, БЕЗ сброса питания)
#   ./99-revert-to-stock.sh all     — все 3 MCU в сток по порядку (MAIN→THR→BOX)
#   ./99-revert-to-stock.sh check   — проверить версии прошивок MCU (THR+BOX)
#
# РЕЖИМ ВХОДА В БУТЛОАДЕР (2-й аргумент, для main|thr|box|all):
#   auto     (по умолчанию) — сам определит: плата уже в буте -> шьём сразу, иначе переведём из работы
#   --normal (--run)        — плата в РАБОЧЕМ режиме, перевести в бут скриптом (прежнее поведение)
#   --dfu    (--boot)       — плата УЖЕ в буте (переведена руками), шить немедленно, не искать by-id
# Примеры:  ./99-revert-to-stock.sh main --dfu      ./99-revert-to-stock.sh all --normal
#
# Тот же метод что прошивка на mainline, только стоковые бинари. Голова цела при провале handshake.

set -euo pipefail
THR_DEV=/dev/ttyAMA0
# Прошивки берём из stock_firmware/ рядом со скриптом (кладутся в комплект),
# с фолбэком на ~/stock_fw/ (куда их раньше распаковывали вручную из Q2_V1.1.1.zip).
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
pick_fw(){  # pick_fw QD_Q2_MCU -> первый существующий путь
  for d in "$SCRIPT_DIR/stock_firmware" "$HOME/stock_fw"; do
    [ -f "$d/$1" ] && { echo "$d/$1"; return 0; }
  done
  echo "$SCRIPT_DIR/stock_firmware/$1"   # путь по умолчанию для сообщения об ошибке
}
STOCK_MAIN=$(pick_fw QD_Q2_MCU)
STOCK_THR=$(pick_fw QD_Q2_THR)
STOCK_BOX=$(pick_fw mcu_box_to_v2_1.1.3.bin)   # стоковая прошивка бокса (33776б, SHA c09aa5e0)

# UART-тулзы: из комплекта qidi_uart_tools/ (для работы БЕЗ предварительного install-all),
# фолбэк на ~/ (куда install-all их копирует). Скрипт самодостаточен для передачи людям.
if [ -d "$SCRIPT_DIR/qidi_uart_tools" ] && [ -x "$SCRIPT_DIR/qidi_uart_tools/hid-flash" ]; then
  TOOLS="$SCRIPT_DIR/qidi_uart_tools"
else
  TOOLS="$HOME"
fi

# --- режим входа в бутлоадер (auto|normal|dfu), 2-й аргумент ---
BOOTMODE=auto

die(){ echo "!! $*" >&2; exit 1; }
info(){ echo "== $*"; }

# * grep -a ОБЯЗАТЕЛЕН: в выводе dfu-util поле serial="5REN<мусорные байты>S" делает поток
#   бинарным -> обычный grep молча не отдаёт совпадений и плата ЛОЖНО "не найдена".
dfu_present(){ sudo dfu-util -l 2>/dev/null | grep -qai '28e9:0189'; }
# BOX в буте = появился MKS COLOR BOOT по by-id.
box_in_boot(){ ls /dev/serial/by-id/usb-*MKS_COLOR*BOOT*-if00 >/dev/null 2>&1; }
# THR в буте: by-id у него нет (GPIO-UART) -> "в буте" = не отвечает как Klipper-MCU (dict пуст).
thr_in_boot(){ [ -z "$(thr_reset_raw)" ]; }

cmd_main(){
  command -v dfu-util >/dev/null || die "нет dfu-util"
  [ -f "$STOCK_MAIN" ] || die "нет $STOCK_MAIN (положите QD_Q2_MCU в stock_firmware/ рядом со скриптом или в ~/stock_fw/)"
  # klipper держит serial MAIN → flashtool падает "in use". Стопаем (как в thr/box).
  sudo systemctl stop klipper 2>/dev/null; sleep 1
  # --- вход в DFU: плата уже там / перевести из рабочего режима ---
  if [ "$BOOTMODE" = dfu ] || { [ "$BOOTMODE" = auto ] && dfu_present; }; then
    dfu_present || die "режим --dfu, но GD32 DFU (28e9:0189) не виден. Проверьте USB или переведите плату в DFU."
    info "MAIN уже в DFU (28e9:0189) — перевод из рабочего режима пропущен"
  else
    local MAIN
    MAIN=$(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || true)
    [ -z "$MAIN" ] && MAIN=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 2>/dev/null | head -1 || true)
    # * MKS_DRIVER_BOOT (28e9:018a) - ПРОМЕЖУТОЧНАЯ стадия входа в бут:
    #   плата уже приняла запрос, но до GD32 DFU (0189) ещё не дошла.
    #   Найдено на железе 2026-09-08: скрипт падал "MAIN не найден", хотя
    #   плата была В ПРОЦЕССЕ перехода. Ждём DFU, прежде чем сдаваться.
    if [ -z "$MAIN" ] && ls /dev/serial/by-id/usb-MKS_DRIVER_BOOT_*-if00 >/dev/null 2>&1; then
      info "MAIN в промежуточной стадии (MKS_DRIVER_BOOT) - жду GD32 DFU до 60с"
      for i in $(seq 1 60); do dfu_present && break; sleep 1; done
      if dfu_present; then
        info "MAIN вошёл в DFU"; info "прошиваю СТОКОВЫЙ MAIN"
        sudo dfu-util -a 0 -s 0x08008000:leave -D "$STOCK_MAIN"
        info "MAIN на стоке"; return 0
      fi
    fi
    [ -z "$MAIN" ] && die "MAIN не найден на шине и не в DFU. Если перевели плату в DFU руками — запустите: $0 main --dfu"
    # ВАЖНО: dfu-util -l требует sudo (иначе LIBUSB_ERROR_ACCESS и ложное "не найден").
    # Плата проходит: 28e9:018a (DRIVER_BOOT) → сама → 28e9:0189 (GD32 DFU). Ждём именно 0189.
    # ★ РЕТРАИ (2026-09-09): запрос в бутлоадер НЕ ВСЕГДА срабатывает с первого раза —
    #   плата остаётся в рабочем режиме. Ловилось дважды: со второго запуска проходит.
    #   Прежняя версия делала ОДНУ попытку и ждала всего 12с, потом die.
    #   Столько же попыток и то же окно, что в install-all.sh (3 x 45с).
    for mtry in 1 2 3; do
      info "MAIN: $MAIN — в бутлоадер (попытка $mtry)"
      ~/klippy-env/bin/python ~/katapult/scripts/flashtool.py -d "$MAIN" -r >/dev/null 2>&1 || true
      for i in $(seq 1 45); do dfu_present && break; sleep 1; done
      dfu_present && { info "MAIN вошёл в DFU (попытка $mtry)"; break; }
      # плата могла вернуться в работу под другим именем — перечитываем
      MAIN=$(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || true)
      [ -z "$MAIN" ] && MAIN=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 2>/dev/null | head -1 || true)
      [ -z "$MAIN" ] && break
    done
    dfu_present || die "GD32 DFU (28e9:0189) не появился за 3 попытки — повторите запуск (проверьте кабель MAIN↔RPi)"
  fi
  info "прошиваю СТОКОВЫЙ MAIN"
  sudo dfu-util -a 0 -s 0x08008000:leave -D "$STOCK_MAIN"
  info "MAIN на стоке"
}

# Прочитать raw msgid команды reset из текущего словаря головы.
# raw=88 (msgid 88) => голова на СТОКЕ (KLP_MCU_THR_V2). raw<0 (напр. -16=>112) => mainline.
# Это самый РАННИЙ и надёжный сигнал "уже сток" — заметен ДО всякой прошивки.
thr_reset_raw(){
  "$TOOLS/serial_com_dict" "$THR_DEV" >/dev/null 2>&1
  "$TOOLS/zlib_decompress" >/dev/null 2>&1
  python3 -c "import json;d=json.load(open('dict.json'));print([v for k,v in d['commands'].items() if k=='reset'][0])" 2>/dev/null
}

# Один заход прошивки стоком. Печатает raw msgid ДО заливки.
flash_thr_stock_once(){
  local raw; raw=$(thr_reset_raw)
  local msgid=$(( raw < 0 ? 128 + raw : raw ))
  echo "   reset raw=$raw → msgid=$msgid"
  "$TOOLS/serial_com" "$THR_DEV" --cmd="$msgid" >/dev/null 2>&1 || true
  sleep 2
  timeout 40 "$TOOLS/hid-flash" "$STOCK_THR" "$THR_DEV" >/dev/null 2>&1 || true
}

cmd_thr(){
  [ -f "$STOCK_THR" ] || die "нет $STOCK_THR (положите QD_Q2_THR в stock_firmware/ рядом со скриптом или в ~/stock_fw/)"
  for f in hid-flash serial_com serial_com_dict zlib_decompress; do
    [ -x "$TOOLS/$f" ] || die "нет тулзы $TOOLS/$f (должна быть в qidi_uart_tools/ комплекта)"
  done
  info "останавливаю klipper"
  sudo systemctl stop klipper; sleep 2
  cd ~   # рабочая папка для dict.json (нужны права записи)

  # --- THR: by-id нет (GPIO-UART). "Уже в буте" = не отвечает как Klipper-MCU (dict пуст).
  # Тогда reset по msgid слать НЕКУДА и НЕ НУЖНО — сразу hid-flash.
  if [ "$BOOTMODE" = dfu ] || { [ "$BOOTMODE" = auto ] && thr_in_boot; }; then
    info "THR уже в бутлоадере (не отвечает как MCU) — шью напрямую hid-flash"
    local okb=0 b
    for b in 1 2 3 4 5 6 7 8; do
      echo "-- заход $b (прямой hid-flash) --"
      timeout 40 "$TOOLS/hid-flash" "$STOCK_THR" "$THR_DEV" >/dev/null 2>&1 || true
      sleep 3
      [ "$(thr_reset_raw)" = "88" ] && { echo ">>> raw=88 — THR на стоке (KLP_MCU_THR_V2)"; okb=1; break; }
      echo "   голова ещё не отвечает стоком — повтор"
    done
    [ "$okb" = 1 ] || die "THR не прошился за 8 заходов (прямой режим). Голова ЦЕЛА, обесточивать НЕ нужно — повторите."
    info "готово. THR стоковый KLP_MCU_THR_V2."
    return 0
  fi

  # ★★★ ДЕТЕКТ УСПЕХА — ТОЛЬКО ПО RAW msgid команды reset (dict головы). raw=88 => СТОК.
  #   Почему НЕ hid-flash: "no ok receive" у THR ЛОЖНЫЕ (прошивка легла, хендшейк ругается).
  #   Почему НЕ console.py: на СТОКОВОЙ голове (klipper остановлен) он ВИСНЕТ, timeout не всегда
  #     убивает чисто (проверено 2026-07-31: зависал, рвал SSH, оставлял зомби-процессы).
  #   raw читается мгновенно из dict и НЕ врёт: 88=сток(KLP_MCU_THR_V2), <0(напр.-16=>112)=mainline.
  # Голова шьётся с ПЕРВОГО раза. Логика: raw уже 88 => сток, не шьём зря. Иначе шьём и перечитываем raw.
  local ok=0
  for attempt in $(seq 1 8); do
    echo "-- заход $attempt --"

    # 0) голова УЖЕ сток? (raw=88) — не перешиваем зря
    local pre_raw; pre_raw=$(thr_reset_raw)
    if [ "$pre_raw" = "88" ]; then
        echo ">>> raw=88 — THR на стоке (KLP_MCU_THR_V2), заход $attempt"; ok=1; break
    fi
    echo "   raw=$pre_raw (не сток) — прошиваю стоком"

    # 1) прошивка + 2) перечитать raw (ждём чуть на переэнумерацию UART)
    flash_thr_stock_once
    sleep 3
    local post_raw; post_raw=$(thr_reset_raw)
    if [ "$post_raw" = "88" ]; then
        echo ">>> raw=88 после прошивки — THR на стоке, заход $attempt"; ok=1; break
    fi
    echo "   после прошивки raw=$post_raw — повтор"; sleep 1
  done
  [ "$ok" = 1 ] || die "THR не прошился за 8 заходов. Просто запустите ещё раз (голова ЦЕЛА, обесточивать НЕ нужно)."
  info "готово. THR стоковый KLP_MCU_THR_V2. (Klipper mainline его не поднимет — ожидаемо.)"
}

# --- BOX → сток (метод QIDI: serial_com reset -> COLOR BOOT -> hid-flash, БЕЗ сброса питания) ---
# Тот же метод что flash_box.sh, только стоковый бин. 🚨 НИКОГДА dfu-util/flashtool -r/leave (→ df11 = вешает плату).
# один заход прошивки бокса стоком: reset -> тугой ловец COLOR BOOT -> hid-flash. Успех = pkg+<End> без no ok.
flash_box_stock_once(){
  local BOX
  BOX=$(ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 2>/dev/null | head -1 || true)
  [ -z "$BOX" ] && BOX=$(ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 2>/dev/null | head -1 || true)
  [ -z "$BOX" ] && { echo "   бокс не Klipper-MCU (уже в буте?) — пробую COLOR BOOT напрямую"; }
  if [ -n "$BOX" ]; then
    "$TOOLS/serial_com_dict" "$BOX" >/dev/null 2>&1
    "$TOOLS/zlib_decompress" >/dev/null 2>&1
    local msgid
    msgid=$(python3 -c "import json;d=json.load(open('dict.json'));print([v for k,v in d['commands'].items() if k=='reset'][0])" 2>/dev/null)
    [ -n "$msgid" ] || return 1
    [ "$msgid" -le 0 ] 2>/dev/null && msgid=$((128 + msgid))
    echo "   reset msgid=$msgid -> COLOR BOOT"
    "$TOOLS/serial_com" "$BOX" --cmd="$msgid" >/dev/null 2>&1 || true
  fi
  # ТУГОЙ ловец COLOR BOOT БЕЗ sleep (окно короткое — иначе бокс уходит в app раньше hid-flash <start>)
  local CB="" i
  for i in $(seq 1 400); do
    CB=$(ls /dev/serial/by-id/usb-*MKS_COLOR*BOOT*-if00 2>/dev/null | head -1)
    [ -n "$CB" ] && break
  done
  [ -z "$CB" ] && { echo "   COLOR BOOT не появился"; return 1; }
  local out
  out=$("$TOOLS/hid-flash" "$STOCK_BOX" "$CB" 2>&1 || true)
  echo "$out" | grep -qE 'pkg_cnt: [0-9]+' && echo "$out" | grep -q 'Sending <End>' && ! echo "$out" | grep -qi 'no ok'
}

cmd_box(){
  [ -f "$STOCK_BOX" ] || die "нет $STOCK_BOX (положите mcu_box_to_v2_1.1.3.bin в stock_firmware/)"
  for f in hid-flash serial_com serial_com_dict zlib_decompress; do
    [ -x "$TOOLS/$f" ] || die "нет тулзы $TOOLS/$f (должна быть в qidi_uart_tools/ комплекта)"
  done
  # --- BOX: "уже в буте" = виден MKS COLOR BOOT. Тогда by-id рабочего MCU искать НЕ надо. ---
  if [ "$BOOTMODE" = dfu ] || { [ "$BOOTMODE" = auto ] && box_in_boot; }; then
    box_in_boot || die "режим --dfu, но COLOR BOOT не виден. Переведите бокс в бут или используйте --normal."
    info "BOX уже в бутлоадере (MKS COLOR BOOT) — перевод из рабочего режима пропущен"
  else
    ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 >/dev/null 2>&1 \
      || ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 >/dev/null 2>&1 \
      || die "бокс не найден на шине. Если перевели его в бут руками — запустите: $0 box --dfu"
  fi
  info "останавливаю klipper"
  sudo systemctl stop klipper 2>/dev/null; sleep 1
  cd ~
  # 🚨 COLOR BOOT-окно короткое, hid-flash <start> часто не успевает -> нужен ретрай (до 5 заходов).
  # ⚠️ ПРОВЕРКА УСПЕХА — ТОЛЬКО по by-id (бокс стал QIDI_BOX_V2), НЕЗАВИСИМО от вывода hid-flash:
  # hid-flash при боксе капризен и его grep-критерий может не совпасть, ХОТЯ прошивка реально легла
  # (было: ложная «не откатился», а бокс уже сток). Поэтому после КАЖДОГО захода проверяем by-id.
  local ok=0 att j
  for att in 1 2 3 4 5; do
    echo "-- заход $att --"
    flash_box_stock_once || true
    # ждём переключения бокса на стоковый app (by-id -> QIDI_BOX_V2, до 40с) — независимо от grep
    for j in $(seq 1 20); do
      sleep 2
      ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 >/dev/null 2>&1 && { ok=1; break; }
    done
    [ "$ok" = 1 ] && { echo ">>> BOX на стоке QIDI_BOX_V2 (заход $att)"; break; }
    echo "   повтор (COLOR BOOT-затык — норма для бокса)"; sleep 1
  done
  [ "$ok" = 1 ] || die "BOX не откатился за 5 заходов. Повторите (бокс цел, метод serial_com->COLOR BOOT->hid-flash)."
  info "готово. BOX стоковый (QIDI_BOX_V2)."
}

cmd_check(){
  # Тот же метод, что install-all «ШАГ 2 Связь с платами»: MAIN и BOX по BY-ID
  # (сток = QIDI_*, mainline = stm32f40x — определяется мгновенно и надёжно, БЕЗ console),
  # THR по UART через console.py (у него нет by-id). Всегда чёткий однозначный ответ.
  sudo systemctl stop klipper 2>/dev/null || true; sleep 1

  # --- MAIN --- сток: QIDI_MAIN_V2_*, mainline: stm32f407xx_*
  if   ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 >/dev/null 2>&1; then
       echo "  MAIN : СТОК     (QIDI_MAIN_V2)"
  elif ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 >/dev/null 2>&1; then
       echo "  MAIN : mainline (stm32f407xx)"
  else echo "  MAIN : не на шине (в DFU? проверьте USB)"; fi

  # --- BOX --- сток: QIDI_BOX_V2_*, mainline: stm32f401xc_*
  if   ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 >/dev/null 2>&1; then
       echo "  BOX  : СТОК     (QIDI_BOX_V2)"
  elif ls /dev/serial/by-id/usb-Klipper_stm32f401xc_*-if00 >/dev/null 2>&1; then
       echo "  BOX  : mainline (stm32f401xc)"
  else echo "  BOX  : не на шине"; fi

  # --- THR --- нет by-id (GPIO-UART). Определяем по RAW msgid команды reset (dict головы):
  # raw=88 => СТОК (KLP_MCU_THR_V2), raw<0 (напр. -16=>112) => mainline. НЕ через console.py:
  # он ВИСНЕТ на стоковой голове (klipper остановлен), timeout не всегда убивает — рвал SSH,
  # оставлял зомби (проверено 2026-07-31). raw читается мгновенно и не виснет.
  cd ~ 2>/dev/null
  local raw
  raw=$(thr_reset_raw)
  if   [ "$raw" = "88" ];        then echo "  THR  : СТОК     (KLP_MCU_THR_V2, raw=88)"
  elif [ -n "$raw" ];           then echo "  THR  : mainline (raw=$raw)"
  else echo "  THR  : не ответил (голова в буте? повторите; или klipper поднимет)"; fi
}

cmd_all(){
  info "ПОЛНЫЙ откат всех 3 MCU в сток: MAIN -> THR -> BOX (режим входа в бут: $BOOTMODE)"
  # ВНИМАНИЕ: --dfu для all означает, что В БУТУ УЖЕ ВСЕ ТРИ платы. Обычно так не бывает —
  # для смешанного случая используйте auto (сам разберётся по каждой плате отдельно).
  cmd_main
  cmd_thr
  cmd_box
  echo ""; info "=== ИТОГ ==="; cmd_check
}

# --- 2-й аргумент: режим входа в бутлоадер ---
case "${2:-}" in
  ""|auto)            BOOTMODE=auto ;;
  --normal|--run|normal|run)   BOOTMODE=normal ;;
  --dfu|--boot|dfu|boot)       BOOTMODE=dfu ;;
  *) die "неизвестный режим \"$2\" (ожидается: auto | --normal | --dfu)" ;;
esac

case "${1:-}" in
  main)  cmd_main ;;
  thr)   cmd_thr ;;
  box)   cmd_box ;;
  all)   cmd_all ;;
  check) cmd_check ;;
  *) cat <<USAGE
использование: $0 {main|thr|box|all|check} [auto|--normal|--dfu]

  main | thr | box | all   что прошить стоком
  check                    показать текущие версии прошивок MCU

режим входа в бутлоадер (2-й аргумент):
  auto       (по умолчанию) плата уже в буте -> шьём сразу; иначе переведём из рабочего режима
  --normal   плата в рабочем режиме, перевести в бут скриптом
  --dfu      плата УЖЕ в буте (переведена руками) — шить немедленно

примеры:
  $0 main --dfu       мать переведена в DFU руками
  $0 all --normal     все три из рабочего режима
  $0 box              авто-определение
USAGE
     exit 1 ;;
esac
