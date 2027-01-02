#!/usr/bin/env python3
"""Compares where a 3MF of the desktop app and our core put the objects:

    compare_places.py CASE DESKTOP.3mf OBJECTS.json

OBJECTS.json is the output of slicer-cli --list objects. Objects with the same name are interchangeable. The desktop app puts
further plates in rows and the core puts them side by side, so objects for which there was no room are only counted.
"""
import json
import re
import sys
import zipfile

case, project, objects = sys.argv[1:4]
PLATE = 256

with zipfile.ZipFile(project) as archive:
    settings = archive.read("Metadata/model_settings.config").decode()
    model = archive.read("3D/3dmodel.model").decode()
names = dict(re.findall(r'<object id="(\d+)"[^>]*>\s*<metadata key="name" value="([^"]*)"', settings))


def on_plate(place):
    return all(0 <= value <= PLATE for value in place[1][9:11])


desktop = [(names[number], [float(value) for value in matrix.split()])
           for number, matrix in re.findall(r'<item objectid="(\d+)"[^>]*transform="([^"]*)"', model)]
with open(objects) as file:
    core = [(item["name"], [item["matrix"][i] for i in (0, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14)]) for item in json.load(file)]
desktop_plate, core_plate = [list(filter(on_plate, places)) for places in (desktop, core)]


def distance(a, b):
    return max(abs(x - y) for x, y in zip(a[1][:11], b[1][:11]))


worst = 0
same = len(core) == len(desktop) and sorted(name for name, _ in core_plate) == sorted(name for name, _ in desktop_plate)
for place in core_plate if same else []:
    best = min((other for other in desktop_plate if other[0] == place[0]), key=lambda other: distance(other, place))
    desktop_plate.remove(best)
    worst = max(worst, distance(best, place))
if not core_plate or not same or worst > 0.01:
    sys.exit(f"{case}: DIFFERENT, {len(core_plate)} and {len(desktop_plate)} objects on the plate, up to {worst:.3f} mm apart")
print(f"{case}: identical, {len(core_plate)} of {len(core)} objects on the plate")
