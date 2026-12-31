#!/usr/bin/env python3
"""Merge the kit pin settings into the active Moonraker config."""
import re
import sys
from pathlib import Path

target, template = map(Path, sys.argv[1:3])
hh_pin, klipper_pin = sys.argv[3:]
if not all(re.fullmatch(r"[a-f0-9]{40}", value) for value in (hh_pin, klipper_pin)):
    raise SystemExit("Expected full Git commit hashes")

pins = {"update_manager happy-hare": hh_pin, "update_manager klipper": klipper_pin}
text = target.read_text(encoding="utf-8")
template_text = template.read_text(encoding="utf-8")
header = r"^[ \t]*\[([^\]\n]+)\][ \t]*(?:[#;][^\n]*)?$"
sections = re.split(header, template_text, flags=re.M)
for name, defaults in zip(sections[1::2], sections[2::2]):
    defaults = re.sub(r"(?m)^pinned_commit:.*$", f"pinned_commit: {pins[name]}", defaults.strip())
    match = re.search(
        rf"(?m)^[ \t]*\[{re.escape(name)}\][ \t]*(?:[#;][^\n]*)?\n"
        rf"(?P<body>(?s:.*?))(?={header}|\Z)", text
    )
    if not match:
        text = f"{text.rstrip()}\n\n[{name}]\n{defaults}\n"
        continue
    body = match["body"].rstrip()
    for line in defaults.splitlines():
        key = line.split(":", 1)[0]
        if key not in {"primary_branch", "pinned_commit"}:
            continue
        setting = rf"(?m)^[ \t]*{key}[ \t]*[:=][^\n]*$"
        if re.search(setting, body):
            body = re.sub(setting, line, body, count=1)
        else:
            body += f"\n{line}"
    text = text[:match.start("body")] + body.strip("\n") + "\n\n" + text[match.end():]

target.write_text(text.rstrip() + "\n", encoding="utf-8")
