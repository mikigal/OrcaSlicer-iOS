#!/usr/bin/env python3
"""Compares toolpaths whose numbers can differ by 0.001, because they were rounded after a different calculation:

    compare_rounded.py CASE DESKTOP.txt CORE.txt

The progress of the print (M73) is written when a share of the time has passed, so it can come one line earlier or later.
"""
import re
import sys

case, *files = sys.argv[1:4]
NUMBER = re.compile(r"(?<=[A-Z])-?\d*\.?\d+")


def read(path):
    """The lines without M73, and each M73 with the number of lines before it."""
    lines, progress = [], []
    with open(path) as file:
        for line in file.read().splitlines():
            if line.startswith("M73 "):
                progress.append((line, len(lines)))
            else:
                lines.append(line)
    return lines, progress


def is_near(one, other):
    return one == other or NUMBER.sub("#", one) == NUMBER.sub("#", other) and all(
        abs(float(a) - float(b)) < 0.0011 for a, b in zip(NUMBER.findall(one), NUMBER.findall(other)))


(desktop, desktop_progress), (core, core_progress) = map(read, files)
same_progress = len(desktop_progress) == len(core_progress) and all(
    one == other and abs(place - other_place) <= 1 for (one, place), (other, other_place) in zip(desktop_progress, core_progress))
if not core or len(desktop) != len(core) or not same_progress or not all(map(is_near, desktop, core)):
    sys.exit(1)
rounded = sum(one != other for one, other in zip(desktop, core))
print(f"{case}: identical, {len(core) + len(core_progress)} lines, {rounded} of them rounded in another way")
