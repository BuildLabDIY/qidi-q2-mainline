#!/usr/bin/env python3
"""Use the recipient's stock heater calibration with the mainline template."""
import configparser
import math
import re
import sys
from pathlib import Path

stock_path, template_path, *output = map(Path, sys.argv[1:])
stock = stock_path.read_text(encoding="utf-8-sig")
template = template_path.read_text(encoding="utf-8")
marker = re.search(r"(?m)^#\*# <-+ SAVE_CONFIG -+>", stock)
active = stock[:marker.start()] if marker else stock
saved_lines = [re.sub(r"^#\*# ?", "", l) for l in stock[marker.end():].splitlines() if l.startswith("#*#")] if marker else []
while saved_lines and not saved_lines[0].lstrip().startswith("["):
    saved_lines.pop(0)  # skip "DO NOT EDIT ..." header and blank lines before first section
saved = "\n".join(saved_lines)
source = configparser.ConfigParser(strict=False, interpolation=None)
source.read_string(active)
source.read_string(saved)
sections = re.split(r"(?m)^(\[(?:extruder|heater_bed|heater_generic chamber)\])$", template)
for index in range(1, len(sections), 2):
    name = sections[index][1:-1]
    if not source.has_section(name) or not source.has_option(name, "control"):
        raise SystemExit(f"Stock printer.cfg is missing [{name}] control")
    control = source[name]["control"].split("#", 1)[0].strip().lower()
    if control not in {"pid", "watermark"}:
        raise SystemExit(f"Unsupported stock control [{name}]: {control}")
    required = ("control", "pid_kp", "pid_ki", "pid_kd") if control == "pid" else ("control",)
    optional = ("pressure_advance", "pressure_advance_smooth_time") if name == "extruder" else ()
    if any(not source.has_option(name, key) for key in required):
        raise SystemExit(f"Stock printer.cfg is missing [{name}] PID coefficients")
    body = sections[index + 1].rstrip()
    for key in (*required, *optional):
        if source.has_option(name, key):
            value = source[name][key].split("#", 1)[0].strip()
            if key != "control" and not math.isfinite(float(value)):
                raise SystemExit(f"Invalid stock value [{name}] {key}")
            body += f"\n{key}: {value}"
    sections[index + 1] = body + "\n\n"
if output:
    output[0].write_text("".join(sections).rstrip() + "\n", encoding="utf-8")
