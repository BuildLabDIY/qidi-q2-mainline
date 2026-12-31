#!/bin/bash
# 02-flash-mcu.sh — сборка и прошивка MAIN + THR на mainline Klipper (без ST-Link).
# QIDI Q2 → mainline. Запускать НА RPi (SSH). Читайте 02-flash-mcu.md перед запуском.
#
# Использование:
#   ./02-flash-mcu.sh patch        — применить патчи Q2 к ~/klipper (один раз)
#   ./02-flash-mcu.sh main         — собрать и прошить MAIN (USB DFU)
#   ./02-flash-mcu.sh thr          — собрать и прошить THR (UART hid-flash)
#   ./02-flash-mcu.sh check        — проверить состояние обоих MCU
#
# Прошивка THR капризна (no ok receive) — скрипт делает несколько попыток. Голова цела при провале.

set -euo pipefail
KLIPPER=~/klipper
MSREPO=~/Qidi_Q2_Mainline_Klipper
THR_DEV=/dev/ttyAMA0
KNOWN_GOOD_KLIPPER=187481e2514f30fbaa19241869f4485ab4289cea

die(){ echo "!! $*" >&2; exit 1; }
info(){ echo "== $*"; }

need_tools(){
  for t in "$@"; do command -v "$t" >/dev/null 2>&1 || die "нет утилиты: $t (см. 01-host-prep.md)"; done
}

KNOWN_GOOD_KATAPULT=b0bf421069e2aab810db43d6e15f38817d981451
cmd_patch(){
  [ -d "$MSREPO" ] || git clone https://github.com/MisterSheikh/Qidi_Q2_Mainline_Klipper.git "$MSREPO"
  [ -d ~/katapult ] || git clone https://github.com/Arksine/katapult.git ~/katapult   # только для flashtool -r
  # ВАЖНО: apply_patch.sh требует ЧИСТЫЕ рабочие деревья ОБОИХ репо (klipper И katapult).
  # Свежий MainsailOS-клон Klipper новее known-good → checkout на старый коммит + повторные
  # запуски оставляют dirty-состояние ("Repository has local changes"). Жёстко чистим:
  info "фиксирую klipper на known-good $KNOWN_GOOD_KLIPPER (reset --hard + clean)"
  ( cd "$KLIPPER" && git fetch --all -q && git reset --hard "$KNOWN_GOOD_KLIPPER" && git clean -fd )
  info "фиксирую katapult на known-good $KNOWN_GOOD_KATAPULT (reset --hard + clean)"
  ( cd ~/katapult && git fetch --all -q && git reset --hard "$KNOWN_GOOD_KATAPULT" && git clean -fd )
  info "apply_patch.sh"
  ( cd "$MSREPO" && ./apply_patch.sh )
  info "патчи применены. Дальше: ./02-flash-mcu.sh main  и  ./02-flash-mcu.sh thr"
}

build_main(){
  info "сборка MAIN (GD32F425)"
  cp "$MSREPO/klipper_patch/.main_mcu.config" "$KLIPPER/.config"
  # ★ 2026-09-28: флаг переименован STM32F4_GD32_USB_INIT_WORKAROUND -> STM32F4_GD32_USB
  #   (новый offline/q2_usb_only.patch). .main_mcu.config из репо Шейха несёт СТАРОЕ имя:
  #   без этой строки olddefconfig молча выкинет флаг и USB на MAIN НЕ ПОДНИМЕТСЯ.
  #   Старое имя не трогаем — оно нужно запасному пути через apply_patch.sh.
  grep -q '^CONFIG_STM32F4_GD32_USB=y' "$KLIPPER/.config" || echo 'CONFIG_STM32F4_GD32_USB=y' >> "$KLIPPER/.config"
  ( cd "$KLIPPER" && make olddefconfig && make clean -s && make -j"$(nproc)" )
  cp "$KLIPPER/out/klipper.bin" ~/klipper_main.bin
  info "готово: ~/klipper_main.bin ($(stat -c%s ~/klipper_main.bin) б)"
}

cmd_main(){
  need_tools dfu-util
  # ★ 2026-09-28: РАНЬШЕ klipper тут НЕ останавливался → flashtool -r падал с
  #   "Serial device ... in use" (порт держит klippy) → первый заход ВСЕГДА впустую.
  #   Остановка службы сама шлёт MCU reset: MAIN ~11с сидит в MKS DRIVER_BOOT и
  #   пропадает из by-id. Сборка это окно обычно перекрывает, ниже ещё и ждём явно.
  info "останавливаю klipper (иначе порт MAIN занят)"
  sudo systemctl stop klipper 2>/dev/null; sleep 2
  build_main
  local MAIN i try dfu_ok=0
  for i in $(seq 1 30); do
    MAIN=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || true)
    [ -n "$MAIN" ] && break
    sudo dfu-util -l 2>/dev/null | grep -qi '28e9:0189' && break
    sleep 1
  done
  if [ -z "$MAIN" ]; then
    # MAIN не Klipper-устройство. Но МОЖЕТ уже быть в DFU (28e9:0189) — например,
    # после прерванной прошивки. Тогда flashtool -r не нужен, шьём сразу.
    if sudo dfu-util -l 2>/dev/null | grep -qi '28e9:0189'; then
      info "MAIN уже в GD32 DFU (28e9:0189) — шью напрямую, без flashtool -r"
      sudo dfu-util -a 0 -s 0x08008000:leave -D ~/klipper_main.bin
      sleep 3
      info "MAIN после прошивки: $(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || echo 'НЕ виден — проверьте')"
      return 0
    fi
    die "MAIN не найден в /dev/serial/by-id и не в DFU (проверьте USB-кабель MAIN↔RPi)"
  fi
  # плата: 28e9:018a (DRIVER_BOOT) → сама → 28e9:0189 (GD32 ROM DFU). Ждём 0189.
  # ⏱️ 60с на попытку (было 12 - МАЛО: со стока/капризно DFU появляется до ~40с).
  # ★ 2026-09-28: до 3 запросов, как в install-all.sh — запрос в бутлоадер НЕ ВСЕГДА
  #   срабатывает с первого раза (найдено на железе 2026-09-08).
  for try in 1 2 3; do
    info "MAIN: $MAIN — роняю в бутлоадер (flashtool -r), попытка $try"
    ~/klippy-env/bin/python ~/katapult/scripts/flashtool.py -d "$MAIN" -r || true
    sleep 4
    info "жду GD32 DFU (28e9:0189)... до 60с (flashtool может напечатать timed out - это НЕ ошибка)"
    for i in $(seq 1 60); do sudo dfu-util -l 2>/dev/null | grep -qi '28e9:0189' && { dfu_ok=1; break; }; sleep 1; done
    [ "$dfu_ok" = 1 ] && break
    MAIN=$(ls /dev/serial/by-id/usb-Klipper_QIDI_MAIN_V2_*-if00 /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || true)
    [ -z "$MAIN" ] && break
  done
  sudo dfu-util -l 2>/dev/null | grep -qi '28e9:0189' || die "GD32 DFU (28e9:0189) не появился — повторите (MAIN мог остаться в DFU, при повторе скрипт дошьёт напрямую)"
  info "прошиваю MAIN на 0x08008000"
  sudo dfu-util -a 0 -s 0x08008000:leave -D ~/klipper_main.bin
  sleep 3
  info "MAIN после прошивки: $(ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null | head -1 || echo 'НЕ виден — проверьте')"
}

build_thr(){
  info "сборка THR (GD32F303)"
  cp "$MSREPO/klipper_patch/.th_mcu.config" "$KLIPPER/.config"
  # стоковый бут держит приложение на 0x8008000 (не 0x2000 как Katapult):
  sed -i 's/^CONFIG_FLASH_APPLICATION_ADDRESS=0x8002000/CONFIG_FLASH_APPLICATION_ADDRESS=0x8008000/' "$KLIPPER/.config"
  sed -i 's/^CONFIG_STM32_FLASH_START_2000=y/CONFIG_STM32_FLASH_START_8000=y/' "$KLIPPER/.config" 2>/dev/null || true
  sed -i 's/^\(CONFIG_FLASH_SIZE=\)0x10000/\10x20000/' "$KLIPPER/.config" 2>/dev/null || true
  # .th_mcu.config уже 500000
  ( cd "$KLIPPER" && make olddefconfig && make clean -s && make -j"$(nproc)" )
  cp "$KLIPPER/out/klipper.bin" ~/klipper_thr.bin
  info "готово: ~/klipper_thr.bin ($(stat -c%s ~/klipper_thr.bin) б)"
}

# Успех = дошли до последней страницы И Done, БЕЗ "no ok receive".
# ВНИМАНИЕ: "Finish" печатается И при ошибке — по нему судить НЕЛЬЗЯ.
thr_flash_ok(){ echo "$1" | grep -qE 'pkg_cnt: [0-9]+' && echo "$1" | grep -q '> Done!' && ! echo "$1" | grep -qi 'no ok receive'; }

# Одна попытка через МЯГКИЙ вход (reset из работающего приложения).
flash_thr_soft(){
  # свежий словарь ОБЯЗАТЕЛЬНО (msgid зависит от текущей прошивки THR!)
  ./serial_com_dict "$THR_DEV" >/dev/null 2>&1 || true
  ./zlib_decompress >/dev/null 2>&1 || true
  # проверка что словарь реально вытянут (иначе THR молчит/в бутлоадере — мягкий вход не сработает):
  if [ ! -s dict.json ] || ! python3 -c "import json;json.load(open('dict.json'))" 2>/dev/null; then
    echo "   dict.json пуст/битый — THR не ответил на запрос словаря (возможно уже в бутлоадере)"
    return 2   # сигнал: попробовать прямой hid-flash (THR может уже быть в бутлоадере)
  fi
  local raw msgid
  raw=$(python3 -c "import json;d=json.load(open('dict.json'));print([v for k,v in d['commands'].items() if k=='reset'][0])")
  msgid=$(( raw < 0 ? 128 + raw : raw ))
  echo "   reset raw=$raw → msgid=$msgid"
  ./serial_com "$THR_DEV" --cmd="$msgid" >/dev/null 2>&1 || true
  sleep 2
  local out; out=$(timeout 40 ./hid-flash ~/klipper_thr.bin "$THR_DEV" 2>&1 || true)
  echo "$out" | grep -oE 'pkg_cnt: [0-9]+|no ok receive' | tail -1 | sed 's/^/   /'
  thr_flash_ok "$out"
}

# Одна попытка ПРЯМОГО hid-flash (THR уже в бутлоадере — reset/dict не нужны).
flash_thr_direct(){
  local out; out=$(timeout 40 ./hid-flash ~/klipper_thr.bin "$THR_DEV" 2>&1 || true)
  echo "$out" | grep -oE 'pkg_cnt: [0-9]+|no ok receive' | tail -1 | sed 's/^/   /'
  thr_flash_ok "$out"
}

# Комбинированная попытка: мягкий вход; если словаря нет (THR в бутлоадере) — прямой hid-flash.
flash_thr_once(){
  flash_thr_soft; local rc=$?
  [ $rc -eq 0 ] && return 0
  [ $rc -eq 2 ] && { echo "   пробую прямой hid-flash (THR в бутлоадере)"; flash_thr_direct && return 0; }
  return 1
}

cmd_thr(){
  for f in hid-flash serial_com serial_com_dict zlib_decompress json_reader; do
    [ -x ~/$f ] || die "нет стоковой тулзы ~/$f (см. 01-host-prep.md §0)"
  done
  build_thr
  info "останавливаю klipper, освобождаю $THR_DEV"
  sudo systemctl stop klipper; sleep 2
  cd ~
  local ok=0
  for attempt in $(seq 1 8); do
    echo "-- заход $attempt --"
    if flash_thr_once; then ok=1; echo ">>> THR прошит (заход $attempt)"; break; fi
    echo "   no ok / не завершилось — повтор"
    sleep 1
  done
  sudo systemctl start klipper
  [ "$ok" = 1 ] || die "THR не прошился за 8 заходов. Повторите ./02-flash-mcu.sh thr (голова ЦЕЛА, обесточивать НЕ нужно — у cold-boot урезанное окно ~9 страниц из 40)."
  sleep 10
  cmd_check
}

cmd_check(){
  echo "=== MAIN ==="; ls /dev/serial/by-id/usb-Klipper_stm32f407xx_*-if00 2>/dev/null || echo "MAIN mainline не виден"
  echo "=== BOX ===";  ls /dev/serial/by-id/usb-Klipper_QIDI_BOX_V2_*-if00 2>/dev/null || echo "BOX не виден"
  echo "=== Klipper ==="; curl -s http://localhost:7125/printer/info 2>/dev/null | python3 -c "import sys,json;d=json.load(sys.stdin)['result'];print(d['state'],'|',d.get('state_message','')[:80])" 2>/dev/null || echo "moonraker не отвечает"
}

case "${1:-}" in
  patch) cmd_patch ;;
  main)  cmd_main ;;
  thr)   cmd_thr ;;
  check) cmd_check ;;
  *) echo "использование: $0 {patch|main|thr|check}"; exit 1 ;;
esac
