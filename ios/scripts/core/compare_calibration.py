#!/usr/bin/env python3
"""Compares a calibration of our core with the G-code the desktop app's command line makes of the saved project:

    compare_calibration.py KIND DESKTOP.txt CORE.txt

The command line does not know calibrations, so what the engine does only in a calibration is left out: the lines that set the
tested value with the height, or the speeds and retractions where those are the tested value, and the object labels, which a
calibration does not have. Everything else has to be the same.

The saved file has nine digits for each number, and a point that moves by 0.00001 mm can change the order of lines or where a seam is.
Where that happens, every line type of every layer has to have the same filament, within 0.5 % or 0.05 mm.
"""
import re
import sys
from collections import defaultdict

kind, *files = sys.argv[1:4]
NUMBER = re.compile(r"(?<=[A-Z ])-?\d*\.?\d+")
LEFT_OUT = r"M73 |M62[45]$|; model printing time|; model label id: |; (start|stop) printing object|; object ids of |; estimated first layer|; Calib_"
RETRACTING = r" ?(E-|G1 E)[\d.]+"
SPEED = r" ?F[\d.]+"
VALUE = {
    "temperature": (r"M104 S\d+ ; set nozzle temperature", None),
    "maxFlowrate": (None, f"{SPEED}|{RETRACTING}"),  # a wipe takes longer when the speed is lower
    "pressureAdvanceTower": (r"M900 ", SPEED),
    "pressureAdvancePattern": (r" *G29 A X", None),  # the plate is measured where the lines are and not where the small cubes are
    "flowRatio": (None, None),
    "retraction": (r"G1 E-?[\d.]+( F\d+)?$", RETRACTING),
    "cornering": (r"M205 X", None),
    "vfa": (None, SPEED),
}
line_of_value, part_of_line = VALUE[kind]


def read(path):
    lines = []
    with open(path) as file:
        for line in file.read().splitlines():
            if re.match(LEFT_OUT, line) or line_of_value and re.match(line_of_value, line):
                continue
            if part_of_line:
                line = re.sub(part_of_line, "", line)
            if line not in ("", "G1"):
                lines.append(line)
    return lines


def is_near(one, other):
    return one == other or NUMBER.sub("#", one) == NUMBER.sub("#", other) and all(
        abs(float(a) - float(b)) < 0.0011 for a, b in zip(NUMBER.findall(one), NUMBER.findall(other)))


def filament(lines):
    """The filament of each line type in each layer."""
    found, layer, line_type = defaultdict(float), 0, ""
    for line in lines:
        layer += line == "; CHANGE_LAYER"
        if line.startswith("; FEATURE: "):
            line_type = line[11:]
        extruded = re.match(r"G[123] .*[XYZ].* E(\d*\.?\d+)", line)
        if extruded:
            found[layer, line_type] += float(extruded[1])
    return found


desktop, core = map(read, files)
if core and len(desktop) == len(core) and all(map(is_near, desktop, core)):
    rounded = sum(one != other for one, other in zip(desktop, core))
    print(f"calibration {kind}: identical without the tested value, {len(core)} lines, {rounded} of them rounded in another way")
    sys.exit(0)
amounts, core_amounts = filament(desktop), filament(core)
wrong = [(key, amounts.get(key), core_amounts.get(key)) for key in {**amounts, **core_amounts}
         if abs(amounts.get(key, 0) - core_amounts.get(key, 0)) > max(0.05, 0.005 * amounts.get(key, 0))]
if not core_amounts or wrong:
    print(f"calibration {kind}: DIFFERENT, {len(desktop)} and {len(core)} lines, for example {wrong[:3]}", file=sys.stderr)
    sys.exit(1)
print(f"calibration {kind}: same filament in all {len(core_amounts)} line types of all layers without the tested value, "
      f"{sum(core_amounts.values()):.1f} mm, desktop {sum(amounts.values()):.1f} mm")
