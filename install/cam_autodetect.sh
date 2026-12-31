#!/bin/bash
# =============================================================================
#  cam_autodetect.sh - автоопределение камеры для crowsnest + регистрация в Moonraker
#
#  ЗАЧЕМ:
#  1) В дефолтном crowsnest.conf стоит device: /dev/video0. Это ненадёжно:
#       - номер /dev/videoN плавает при переподключении/добавлении устройств;
#       - у одной камеры несколько video-нод (index0 = поток, index1 = метаданные);
#       - если камеру заменить, путь меняется.
#     Плюс: если камеры из конфига НЕТ на шине - падает ВЕСЬ crowsnest
#     (ERROR: Start of ustreamer failed), systemd ловит start-limit-hit.
#
#  2) Даже когда стрим работает, в Mainsail камеры НЕ ВИДНО, пока она не
#     зарегистрирована в Moonraker (/server/webcams). На чистой установке
#     этой записи нет - камеру нужно добавить.
#
#  ЧТО ДЕЛАЕТ:
#     - ищет первую камеру в /dev/v4l/by-id/*-video-index0;
#     - подставляет её путь + профиль (разрешение/fps/v4l2ctl) в [cam 1];
#     - регистрирует камеру в Moonraker, если её там ещё нет;
#     - камер нет вовсе -> комментирует [cam 1], чтобы crowsnest не падал.
#
#  ЗАПУСК:
#    cam_autodetect.sh auto     определить и применить
#    cam_autodetect.sh status   показать что найдено, ничего не менять
#
#  Вызывается из ExecStartPre юнита crowsnest (по аналогии с box_toggle.sh auto).
# =============================================================================
set -u
CFG="$HOME/printer_data/config/crowsnest.conf"
API="http://localhost:7125"
CAM_NAME="Q2 Camera"

# Профили известных камер: by-id-паттерн -> "разрешение|fps|v4l2ctl"
# icSpring - ШТАТНАЯ камера QIDI Q2.
# ★ Значения ПОДОБРАНЫ ЮЗЕРОМ на живом железе под свой свет (2026-09-09)
#   и сняты с рабочей машины — НЕ заменять заводскими дефолтами QIDI.
#   Отличия от завода: ББ 5600->5000 (теплее), backlight_compensation 0->100.
# ⚠️ Качество картинки регулировке НЕ поддаётся: камера отдаёт готовый MJPEG,
#   сжатый своим чипом (кадр 1080p ~124КБ = ~30 Мбит/с), а параметров
#   compression_quality/bitrate у неё в V4L2 НЕТ. Шина USB тут ни при чём
#   (480 Мбит, занято 6%). Влиять можно только светом и разрешением.
profile_for() {
    case "$1" in
        *icSpring*)
            echo "1920x1080|30|white_balance_automatic=0,white_balance_temperature=5000,brightness=6,contrast=28,saturation=38,gamma=100,sharpness=5,backlight_compensation=100,power_line_frequency=1"
            ;;
        *)
            # неизвестная/сторонняя камера - консервативно, без v4l2-твиков
            echo "1280x720|15|"
            ;;
    esac
}

# Первая реальная камера: только index0 (index1 у UVC - метаданные, не поток)
cam_find() {
    ls /dev/v4l/by-id/*-video-index0 2>/dev/null | head -1
}

apply() {
    local dev="$1" res="$2" fps="$3" ctl="$4"
    python3 - "$CFG" "$dev" "$res" "$fps" "$ctl" <<'PYCAM'
import sys, re
p, dev, res, fps, ctl = sys.argv[1:6]
s = open(p, encoding="utf-8").read()

# раскомментировать [cam 1], если была отключена
s = re.sub(r"^#(\[cam 1\])", r"\1", s, flags=re.M)

def set_key(text, key, val):
    pat = re.compile(r"^(%s\s*:).*$" % re.escape(key), flags=re.M)
    if pat.search(text):
        return pat.sub(lambda m: "%s %s" % (m.group(1), val), text, count=1)
    return re.sub(r"^(device\s*:.*)$", r"\1\n%s: %s" % (key, val), text, count=1, flags=re.M)

s = set_key(s, "device", dev)
s = set_key(s, "resolution", res)
s = set_key(s, "max_fps", fps)

if ctl:
    s = set_key(s, "v4l2ctl", ctl)
else:
    s = re.sub(r"^v4l2ctl\s*:.*\n", "", s, flags=re.M)

open(p, "w", encoding="utf-8", newline="\n").write(s)
PYCAM
}

enable_cam() {
    python3 - "$CFG" <<'PYON'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
new = re.sub(r"^#(\[cam 1\]).*$", r"\1", s, flags=re.M)
if new != s:
    open(p, "w", encoding="utf-8", newline="\n").write(new)
PYON
}

disable_cam() {
    python3 - "$CFG" <<'PYOFF'
import sys, re
p = sys.argv[1]
s = open(p, encoding="utf-8").read()
s = re.sub(r"^(\[cam 1\])", r"#\1   # камер нет на шине", s, flags=re.M)
open(p, "w", encoding="utf-8", newline="\n").write(s)
PYOFF
}

# Регистрация камеры в Moonraker: без неё Mainsail НЕ показывает поток,
# даже если ustreamer работает и снапшот отдаётся.
register_moonraker() {
    local fps="$1"
    local have
    have=$(curl -s -m 5 "$API/server/webcams/list" 2>/dev/null \
        | python3 -c "import sys,json;print(len(json.load(sys.stdin)['result']['webcams']))" 2>/dev/null)
    [ -z "$have" ] && { echo "  moonraker не отвечает - регистрацию пропускаю"; return 0; }
    if [ "$have" -gt 0 ] 2>/dev/null; then
        echo "  в Moonraker уже зарегистрировано камер: $have"
        return 0
    fi
    curl -s -m 5 -X POST "$API/server/webcams/item" \
        -H "Content-Type: application/json" \
        -d "{\"name\":\"$CAM_NAME\",\"service\":\"mjpegstreamer-adaptive\",\"target_fps\":$fps,\"stream_url\":\"/webcam/?action=stream\",\"snapshot_url\":\"/webcam/?action=snapshot\",\"flip_horizontal\":false,\"flip_vertical\":false,\"rotation\":0}" \
        >/dev/null 2>&1 \
        && echo "  камера зарегистрирована в Moonraker: $CAM_NAME" \
        || echo "  !! не удалось зарегистрировать камеру в Moonraker"
}

cur_device() { grep -oP '^device\s*:\s*\K\S*' "$CFG" 2>/dev/null | head -1; }

case "${1:-status}" in
    auto)
        CAM=$(cam_find)
        if [ -z "$CAM" ]; then
            echo "  камер на шине НЕТ -> [cam 1] отключается (иначе crowsnest падает)"
            disable_cam
            exit 0
        fi
        # [cam 1] могла остаться закомментированной после прошлого снятия камеры
        enable_cam
        IFS='|' read -r RES FPS CTL <<< "$(profile_for "$CAM")"
        OLD=$(cur_device)
        if [ "$OLD" = "$CAM" ]; then
            echo "  камера не менялась: $(basename "$CAM")"
        else
            apply "$CAM" "$RES" "$FPS" "$CTL"
            echo "  камера: $(basename "$CAM")"
            echo "  профиль: $RES @ ${FPS}fps"
        fi
        register_moonraker "$FPS"
        exit 0
        ;;
    status)
        CAM=$(cam_find)
        printf "  на шине:     %s\n" "${CAM:-нет}"
        printf "  в конфиге:   %s\n" "$(cur_device)"
        printf "  [cam 1]:     %s\n" "$(grep -qE '^\[cam 1\]' "$CFG" && echo ВКЛЮЧЕНА || echo выключена)"
        printf "  в Moonraker: %s\n" "$(curl -s -m 5 "$API/server/webcams/list" 2>/dev/null | python3 -c "import sys,json;w=json.load(sys.stdin)['result']['webcams'];print(', '.join(c['name'] for c in w) if w else 'НЕТ (Mainsail не покажет!)')" 2>/dev/null)"
        ;;
    *)
        echo "использование: $0 {auto|status}"
        exit 1
        ;;
esac
