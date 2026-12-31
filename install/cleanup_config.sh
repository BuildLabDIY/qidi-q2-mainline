#!/bin/bash
# =============================================================================
#  cleanup_config.sh - убрать мусор из ~/printer_data/config после установки
#
#  ЗАЧЕМ: установщик Happy Hare и скрипты этого комплекта оставляют бэкапы
#  и промежуточные копии конфигов. На рабочем принтере они не нужны и только
#  засоряют список файлов в Mainsail.
#
#  ЗАПУСК:  ./cleanup_config.sh          - показать что будет удалено (dry-run)
#           ./cleanup_config.sh --yes    - удалить
# =============================================================================
set -u
CFG="$HOME/printer_data/config"
DRY=1
[ "${1:-}" = "--yes" ] && DRY=0

cd "$CFG" || { echo "нет каталога $CFG"; exit 1; }

echo "=== Каталог: $CFG ==="
[ $DRY = 1 ] && echo "(dry-run: ничего не удаляется, запусти с --yes)" || echo "(УДАЛЕНИЕ)"
echo ""

total=0
rm_item() {
    [ -e "$1" ] || return 0
    sz=$(du -sk "$1" 2>/dev/null | cut -f1)
    total=$((total + sz))
    if [ $DRY = 1 ]; then
        echo "  [-] $1  (${sz}K)"
    else
        rm -rf "$1" && echo "  удалено: $1  (${sz}K)"
    fi
}

# --- бэкапы установщика Happy Hare ----------------------------
echo "-- бэкапы установщика Happy Hare:"
# ★ v4 именует бэкапы как "<имя>.old-ГГГГММДД-ЧЧММСС" (Makefile: backup_ext),
#   а v3 делал "mmu-2026...". Ловим ОБА, иначе мусор копится молча.
for d in backup_hh_* mmu-2* mmu.old-* printer.cfg.old-* moonraker.conf.old-*; do rm_item "$d"; done

# --- бэкапы, которые делают скрипты этого комплекта ------------------------
echo "-- бэкапы скриптов комплекта (.bak_*):"
for f in *.bak_* *.bak.*; do rm_item "$f"; done

# --- автосохранённые копии printer.cfg (printer-ГГГГММДД_ЧЧММСС.cfg) -------
echo "-- автокопии printer-<дата>.cfg:"
for f in printer-2*.cfg; do rm_item "$f"; done

# --- база стокового конфига (нужна только на этапе сборки printer.cfg) -----
echo "-- временная база конфига:"
rm_item "$HOME/printer_stock_base.cfg"

echo ""
if [ $DRY = 1 ]; then
    echo "ИТОГО будет освобождено: ~${total}K"
    echo "Запусти с --yes чтобы удалить."
else
    echo "ИТОГО освобождено: ~${total}K"
fi

echo ""
echo "=== ЧТО ОСТАЁТСЯ (это нужно, не трогать) ==="
echo "  printer.cfg gcode_macro.cfg MCU_ID.cfg saved_variables.cfg"
echo "  moonraker.conf crowsnest.conf mainsail.cfg KlipperScreen.conf"
echo "  mmu_klipperscreen.conf"
echo "  KAMP/  mmu/"
