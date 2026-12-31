#!/bin/bash
# =============================================================================
#  ui_compact.sh - alternative, compact output style for install-all.sh
# =============================================================================
#  WHY: the default style prints a 3-line banner per step plus a timestamp on
#  every line. On a 16-step install that is a wall of text where a warning is
#  easy to miss.
#
#  This style follows what modern installers do (systemd, docker, apt, cargo):
#    * one line per step, numbered  [ 7/16]
#    * status marker at the START of the line, so the eye scans one column
#    * a step can be UPDATED IN PLACE while it runs (spinner -> result)
#    * timestamps only where they matter (start, end, long operations)
#    * colour used sparingly: green ok, yellow warn, red fail, dim for details
#
#  HOW TO USE: source this file after lang/*.sh in install-all.sh:
#      . "$KIT/lang/ui_compact.sh"
#  It overrides step/info/warn/die, so nothing else has to change.
#
#  DEGRADES GRACEFULLY: no colour and no in-place updates when stdout is not a
#  terminal (piped to tee/a log) - the log stays readable and greppable.
# =============================================================================

# ---- capabilities -----------------------------------------------------------
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    UI_TTY=1
    C_RST=$'\033[0m'; C_DIM=$'\033[2m';  C_B=$'\033[1m'
    C_OK=$'\033[32m'; C_WARN=$'\033[33m'; C_ERR=$'\033[31m'; C_INFO=$'\033[36m'
else
    UI_TTY=0
    C_RST=""; C_DIM=""; C_B=""; C_OK=""; C_WARN=""; C_ERR=""; C_INFO=""
fi

UI_TOTAL=${UI_TOTAL:-16}      # total number of steps (for the [ n/N] counter)
UI_STEP=0
UI_STEP_NAME=""
UI_T0=$(date +%s)
UI_STEP_T0=$UI_T0
UI_WARNINGS=0

_ui_hms(){ printf '%d:%02d' $(( $1 / 60 )) $(( $1 % 60 )); }

# ---- step: one line, updated in place ---------------------------------------
#   [ 7/16] Happy Hare .............................. ok  1:39
step(){
    _ui_close_step
    UI_STEP=$((UI_STEP+1))
    UI_STEP_NAME="$*"
    UI_STEP_T0=$(date +%s)
    if [ "$UI_TTY" = 1 ]; then
        printf '%s[%2d/%d]%s %s ' "$C_DIM" "$UI_STEP" "$UI_TOTAL" "$C_RST" "$UI_STEP_NAME"
    else
        printf '[%2d/%d] %s\n' "$UI_STEP" "$UI_TOTAL" "$UI_STEP_NAME"
    fi
}

# finish the current step line with a result marker
_ui_close_step(){
    [ -z "$UI_STEP_NAME" ] && return 0
    local dt=$(( $(date +%s) - UI_STEP_T0 ))
    if [ "$UI_TTY" = 1 ]; then
        local pad=$(( 46 - ${#UI_STEP_NAME} )); [ $pad -lt 2 ] && pad=2
        printf '%*s%sok%s %s%s%s\n' "$pad" "" "$C_OK" "$C_RST" "$C_DIM" "$(_ui_hms $dt)" "$C_RST"
    else
        printf '       done in %s\n' "$(_ui_hms $dt)"
    fi
    UI_STEP_NAME=""
}

# ---- detail lines: dim, indented, only when they carry information ----------
# Long-running sub-operations still print, but they read as subordinate text.
info(){
    if [ "$UI_TTY" = 1 ] && [ -n "$UI_STEP_NAME" ]; then
        printf '\n'                       # break out of the step line
        UI_STEP_NAME="$UI_STEP_NAME"      # keep the name so the marker still prints
    fi
    printf '        %s%s%s\n' "$C_DIM" "$*" "$C_RST"
}

# ---- warning: never dimmed, counted, repeated in the summary ---------------
warn(){
    UI_WARNINGS=$((UI_WARNINGS+1))
    UI_WARN_LIST="${UI_WARN_LIST:-}${UI_WARN_LIST:+
}  - $*"
    printf '  %s!%s     %s\n' "$C_WARN" "$C_RST" "$*"
}

# ---- fatal: say what failed, where the log is, and stop --------------------
die(){
    if [ "$UI_TTY" = 1 ] && [ -n "$UI_STEP_NAME" ]; then
        local pad=$(( 46 - ${#UI_STEP_NAME} )); [ $pad -lt 2 ] && pad=2
        printf '%*s%sFAILED%s\n' "$pad" "" "$C_ERR" "$C_RST"
        UI_STEP_NAME=""
    fi
    printf '\n%s  install failed at step %d/%d: %s%s\n' "$C_ERR" "$UI_STEP" "$UI_TOTAL" "$UI_STEP_NAME_LAST" "$C_RST"
    printf '  %s\n' "$*"
    printf '  %slog: %s%s\n' "$C_DIM" "$LOG" "$C_RST"
    exit 1
}

# plain banner (used for out-of-band sections such as --reset)
step_plain(){
    _ui_close_step
    printf '\n%s%s%s\n' "$C_B" "$*" "$C_RST"
}

# ---- final summary ----------------------------------------------------------
# One screen the user can act on: what is running, what is not, what to do next.
ui_summary(){
    _ui_close_step
    local dt=$(( $(date +%s) - UI_T0 ))
    printf '\n'
    if [ "$UI_WARNINGS" -eq 0 ]; then
        printf '%s  install complete%s in %s\n' "$C_OK$C_B" "$C_RST" "$(_ui_hms $dt)"
    else
        printf '%s  install complete with %d warning(s)%s in %s\n' \
               "$C_WARN$C_B" "$UI_WARNINGS" "$C_RST" "$(_ui_hms $dt)"
        printf '%s\n' "$UI_WARN_LIST"
    fi
    printf '\n'
}

# ---- state table: printed once at the end, instead of scattered checks -----
# Usage:  ui_row "klipper" "$(systemctl is-active klipper)" ok
#         ui_row "MMU" "gates=4" ok
ui_row(){
    local name="$1" value="$2" kind="${3:-}"
    local mark col
    case "$kind" in
        ok)   mark="+"; col="$C_OK"   ;;
        warn) mark="!"; col="$C_WARN" ;;
        err)  mark="x"; col="$C_ERR"  ;;
        *)    mark=" "; col=""        ;;
    esac
    printf '  %s%s%s %-22s %s\n' "$col" "$mark" "$C_RST" "$name" "$value"
}

# =============================================================================
#  Drop-in replacements for the blocks that print with a bare `echo`
#  (the framework above only covers step/info/warn/die).
# =============================================================================

# ---- header -----------------------------------------------------------------
# Replaces the "####" banner at the top of install-all.sh.
# One line of identity, one line of context. Nothing decorative.
ui_header(){
    printf '\n%s%s%s\n' "$C_B" "${1:-Q2 mainline installer}" "$C_RST"
    printf '%s  %s | log: %s%s\n\n' "$C_DIM" "$(date '+%Y-%m-%d %H:%M')" "$LOG" "$C_RST"
}

# ---- service table ----------------------------------------------------------
# Replaces the `for s in klipper moonraker KlipperScreen` printf loop.
# Marks a service that is running but NOT enabled - it will not survive a reboot,
# which the old two-column output made easy to miss.
ui_services(){
    local s act en kind
    for s in "$@"; do
        act=$(systemctl is-active   "$s" 2>/dev/null)
        en=$(systemctl  is-enabled  "$s" 2>/dev/null)
        if   [ "$act" = active ] && [ "$en" = enabled ]; then kind=ok;   ui_row "$s" "running, enabled at boot" ok
        elif [ "$act" = active ];                        then kind=warn; ui_row "$s" "running, NOT enabled at boot" warn
        else                                                  kind=err;  ui_row "$s" "${act:-missing}" err
        fi
    done
}

# ---- next steps -------------------------------------------------------------
# Replaces the M_FIN_* block. Calibration is what stands between the user and a
# print, so it is the last thing on screen - not buried above a banner.
ui_next(){
    printf '\n  %snext:%s calibration is required before printing\n' "$C_B" "$C_RST"
    printf '    ./calibrate_loadcell.sh   %sbed / load cell (needs a 500 g scale)%s\n' "$C_DIM" "$C_RST"
    [ "${WITH_BOX:-1}" = 1 ] && \
    printf '    ./mmu_calibrate_all.sh    %sbox / MMU (load filament into gate 0)%s\n' "$C_DIM" "$C_RST"
    printf '\n'
}
